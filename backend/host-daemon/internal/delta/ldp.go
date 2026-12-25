package delta

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"
)

const (
	// Magic identifies a LifeOS Delta Patch v1 stream.
	Magic      = "LDP1"
	Version    = uint32(1)
	HeaderSize = 4 + 4 + 8 + 8 + 32 + 32 // 88 bytes

	opEnd    byte = 0x00
	opCopy   byte = 0x01
	opInsert byte = 0x02
	opDiff   byte = 0x03

	anchorLen      = 32
	indexStride    = 16
	minCopyRun     = 16
	maxChunkBytes  = 4 * 1024 * 1024
	maxBucketsLoad = 4
)

// Stats summarizes a generated delta patch.
type Stats struct {
	BaseSize     uint64 `json:"base_size"`
	TargetSize   uint64 `json:"target_size"`
	PatchSize    uint64 `json:"patch_size"`
	BaseSHA256   string `json:"base_sha256"`
	TargetSHA256 string `json:"target_sha256"`
	PatchSHA256  string `json:"patch_sha256"`
}

// Header represents the fixed 88-byte uncompressed LDP1 header.
type Header struct {
	Version      uint32
	BaseSize     uint64
	TargetSize   uint64
	BaseSHA256   [32]byte
	TargetSHA256 [32]byte
}

func encodeHeader(h Header) [HeaderSize]byte {
	var buf [HeaderSize]byte
	copy(buf[0:4], Magic)
	binary.LittleEndian.PutUint32(buf[4:8], h.Version)
	binary.LittleEndian.PutUint64(buf[8:16], h.BaseSize)
	binary.LittleEndian.PutUint64(buf[16:24], h.TargetSize)
	copy(buf[24:56], h.BaseSHA256[:])
	copy(buf[56:88], h.TargetSHA256[:])
	return buf
}

// ReadHeader parses and validates an LDP1 header from r.
func ReadHeader(r io.Reader) (Header, error) {
	var raw [HeaderSize]byte
	if _, err := io.ReadFull(r, raw[:]); err != nil {
		return Header{}, fmt.Errorf("read LDP1 header: %w", err)
	}
	if string(raw[0:4]) != Magic {
		return Header{}, errors.New("invalid delta patch magic")
	}
	h := Header{
		Version:    binary.LittleEndian.Uint32(raw[4:8]),
		BaseSize:   binary.LittleEndian.Uint64(raw[8:16]),
		TargetSize: binary.LittleEndian.Uint64(raw[16:24]),
	}
	if h.Version != Version {
		return Header{}, fmt.Errorf("unsupported delta patch version %d", h.Version)
	}
	copy(h.BaseSHA256[:], raw[24:56])
	copy(h.TargetSHA256[:], raw[56:88])
	return h, nil
}

// anchorIndex stores up to 4 sample offsets per hash bucket over oldData.
// Using a fixed-stride open table keeps build time linear and memory bounded
// even on 50-100 MB APKs containing large zero-padded native libraries.
type anchorIndex struct {
	mask  uint64
	slots [][maxBucketsLoad]int32
}

func hash32Bytes(b []byte) uint64 {
	// Fast FNV-1a-style 64-bit hash over anchorLen bytes.
	const offset64 = 14695981039346656037
	const prime64 = 1099511628211
	var h uint64 = offset64
	for i := 0; i < anchorLen; i += 4 {
		v := binary.LittleEndian.Uint32(b[i : i+4])
		h ^= uint64(v)
		h *= prime64
	}
	return h
}

func isUniformBytes(b []byte) bool {
	first := b[0]
	for i := 1; i < len(b); i++ {
		if b[i] != first {
			return false
		}
	}
	return true
}

func buildAnchorIndex(oldData []byte) *anchorIndex {
	if len(oldData) < anchorLen {
		return nil
	}
	numSamples := (len(oldData) - anchorLen) / indexStride
	size := 1024
	for size < numSamples*2 {
		size <<= 1
	}
	// Cap table size to ~16M buckets max (still plenty for 100+ MB files).
	const maxBuckets = 1 << 24
	if size > maxBuckets {
		size = maxBuckets
	}
	slots := make([][maxBucketsLoad]int32, size)
	for i := range slots {
		slots[i] = [maxBucketsLoad]int32{-1, -1, -1, -1}
	}
	counts := make([]uint8, size)
	mask := uint64(size - 1)
	for pos := 0; pos+anchorLen <= len(oldData); pos += indexStride {
		chunk := oldData[pos : pos+anchorLen]
		if isUniformBytes(chunk) {
			continue
		}
		bucket := hash32Bytes(chunk) & mask
		slotIdx := counts[bucket] % maxBucketsLoad
		slots[bucket][slotIdx] = int32(pos)
		counts[bucket]++
	}
	return &anchorIndex{mask: mask, slots: slots}
}

func matchLenForward(oldData, newData []byte, oldPos, newPos int) int {
	maxLen := len(oldData) - oldPos
	if rem := len(newData) - newPos; rem < maxLen {
		maxLen = rem
	}
	n := 0
	for n+8 <= maxLen {
		if binary.LittleEndian.Uint64(oldData[oldPos+n:]) != binary.LittleEndian.Uint64(newData[newPos+n:]) {
			break
		}
		n += 8
	}
	for n < maxLen && oldData[oldPos+n] == newData[newPos+n] {
		n++
	}
	return n
}

func fuzzyMatchAt(oldData, newData []byte, oldPos, newPos, length int) int {
	if oldPos < 0 || newPos < 0 || oldPos+length > len(oldData) || newPos+length > len(newData) {
		return 0
	}
	same := 0
	for i := 0; i < length; i++ {
		if oldData[oldPos+i] == newData[newPos+i] {
			same++
		}
	}
	return same
}

func (idx *anchorIndex) findBest(oldData, newData []byte, newPos, predictedOld int) (bestPos, bestLen int) {
	if newPos+anchorLen > len(newData) {
		return -1, 0
	}
	// First check predicted offset (handles shifted ARM64 code and shifted ZIP entries).
	if predictedOld >= 0 && predictedOld+anchorLen <= len(oldData) {
		exact := matchLenForward(oldData, newData, predictedOld, newPos)
		if exact >= anchorLen {
			return predictedOld, exact
		}
		if fuzzyMatchAt(oldData, newData, predictedOld, newPos, anchorLen) >= anchorLen*3/4 {
			return predictedOld, anchorLen
		}
	}
	if idx == nil {
		return -1, 0
	}
	needle := newData[newPos : newPos+anchorLen]
	if isUniformBytes(needle) {
		return -1, 0
	}
	bucket := hash32Bytes(needle) & idx.mask
	for _, cand := range idx.slots[bucket] {
		if cand < 0 {
			continue
		}
		pos := int(cand)
		if pos+anchorLen > len(oldData) {
			continue
		}
		if !bytes.Equal(oldData[pos:pos+anchorLen], needle) {
			continue
		}
		l := matchLenForward(oldData, newData, pos, newPos)
		if l > bestLen {
			bestLen = l
			bestPos = pos
		}
	}
	return bestPos, bestLen
}

type patchWriter struct {
	bw *bufio.Writer
}

func (pw *patchWriter) writeUvarint(v uint64) error {
	var tmp [binary.MaxVarintLen64]byte
	n := binary.PutUvarint(tmp[:], v)
	_, err := pw.bw.Write(tmp[:n])
	return err
}

func (pw *patchWriter) writeCopy(oldOffset, length uint64) error {
	if length == 0 {
		return nil
	}
	if err := pw.bw.WriteByte(opCopy); err != nil {
		return err
	}
	if err := pw.writeUvarint(oldOffset); err != nil {
		return err
	}
	return pw.writeUvarint(length)
}

func (pw *patchWriter) writeInsert(data []byte) error {
	for len(data) > 0 {
		chunk := data
		if len(chunk) > maxChunkBytes {
			chunk = chunk[:maxChunkBytes]
		}
		if err := pw.bw.WriteByte(opInsert); err != nil {
			return err
		}
		if err := pw.writeUvarint(uint64(len(chunk))); err != nil {
			return err
		}
		if _, err := pw.bw.Write(chunk); err != nil {
			return err
		}
		data = data[len(chunk):]
	}
	return nil
}

// writeDiffOrCopy emits OP_COPY for exact matching spans >= minCopyRun
// and OP_DIFF for bytes that differ against oldData.
func (pw *patchWriter) writeDiffOrCopy(oldData, newData []byte, oldPos, newPos, length int) error {
	if length <= 0 {
		return nil
	}
	i := 0
	var diffBuf []byte
	diffStartOld := oldPos

	flushDiff := func() error {
		if len(diffBuf) == 0 {
			return nil
		}
		if err := pw.bw.WriteByte(opDiff); err != nil {
			return err
		}
		if err := pw.writeUvarint(uint64(diffStartOld)); err != nil {
			return err
		}
		if err := pw.writeUvarint(uint64(len(diffBuf))); err != nil {
			return err
		}
		if _, err := pw.bw.Write(diffBuf); err != nil {
			return err
		}
		diffBuf = diffBuf[:0]
		return nil
	}

	for i < length {
		// Measure consecutive equal bytes starting at i.
		eq := 0
		for i+eq < length && oldData[oldPos+i+eq] == newData[newPos+i+eq] {
			eq++
		}
		if eq >= minCopyRun {
			if err := flushDiff(); err != nil {
				return err
			}
			if err := pw.writeCopy(uint64(oldPos+i), uint64(eq)); err != nil {
				return err
			}
			i += eq
			continue
		}
		if len(diffBuf) == 0 {
			diffStartOld = oldPos + i
		}
		step := eq
		if step == 0 {
			step = 1
		}
		for k := 0; k < step && i < length; k++ {
			diffBuf = append(diffBuf, newData[newPos+i]-oldData[oldPos+i])
			i++
			if len(diffBuf) >= maxChunkBytes {
				if err := flushDiff(); err != nil {
					return err
				}
				diffStartOld = oldPos + i
			}
		}
	}
	return flushDiff()
}

// Generate writes an LDP1 binary patch transforming oldData into newData to w.
func Generate(oldData, newData []byte, w io.Writer) (Header, error) {
	hdr := Header{
		Version:      Version,
		BaseSize:     uint64(len(oldData)),
		TargetSize:   uint64(len(newData)),
		BaseSHA256:   sha256.Sum256(oldData),
		TargetSHA256: sha256.Sum256(newData),
	}
	rawHdr := encodeHeader(hdr)
	if _, err := w.Write(rawHdr[:]); err != nil {
		return Header{}, err
	}

	gz, err := gzip.NewWriterLevel(w, gzip.BestCompression)
	if err != nil {
		return Header{}, err
	}
	pw := &patchWriter{bw: bufio.NewWriterSize(gz, 256*1024)}

	if len(newData) == 0 {
		if err := pw.bw.WriteByte(opEnd); err != nil {
			return Header{}, err
		}
		if err := pw.bw.Flush(); err != nil {
			return Header{}, err
		}
		return hdr, gz.Close()
	}

	if bytes.Equal(oldData, newData) {
		if err := pw.writeCopy(0, uint64(len(newData))); err != nil {
			return Header{}, err
		}
		if err := pw.bw.WriteByte(opEnd); err != nil {
			return Header{}, err
		}
		if err := pw.bw.Flush(); err != nil {
			return Header{}, err
		}
		return hdr, gz.Close()
	}

	idx := buildAnchorIndex(oldData)

	lastNewEnd := 0
	lastOldEnd := 0
	scan := 0

	for scan < len(newData) {
		predictedOld := lastOldEnd + (scan - lastNewEnd)
		candPos, candLen := idx.findBest(oldData, newData, scan, predictedOld)
		if candPos < 0 || candLen < anchorLen {
			scan++
			continue
		}

		// Try to extend the previous diff region forward and this match backward
		// when the delta offset is close or fuzzy-similar.
		lenF := 0
		if lastOldEnd >= 0 {
			maxF := scan - lastNewEnd
			if rem := len(oldData) - lastOldEnd; rem < maxF {
				maxF = rem
			}
			bestS := 0
			score := 0
			for i := 0; i < maxF; i++ {
				if oldData[lastOldEnd+i] == newData[lastNewEnd+i] {
					score++
				} else {
					score -= 2
				}
				if score > bestS {
					bestS = score
					lenF = i + 1
				}
				// Stop extending forward once quality drops sharply.
				if bestS-score > 64 {
					break
				}
			}
		}

		// Extend backward from the discovered match anchor while bytes match or stay similar.
		lenB := 0
		maxB := scan - (lastNewEnd + lenF)
		if candPos < maxB {
			maxB = candPos
		}
		if maxB > 0 {
			// Exact backward extension first (free COPY bytes).
			for lenB < maxB && oldData[candPos-lenB-1] == newData[scan-lenB-1] {
				lenB++
			}
			// Fuzzy backward extension if close to match quality.
			bestB := lenB
			score := 0
			for k := lenB; k < maxB; k++ {
				if oldData[candPos-k-1] == newData[scan-k-1] {
					score++
				} else {
					score -= 2
				}
				if score > 0 {
					bestB = k + 1
					score = 0
				} else if score < -32 {
					break
				}
			}
			lenB = bestB
		}

		// Flush forward extension from lastOldEnd (DIFF/COPY).
		if lenF > 0 {
			if err := pw.writeDiffOrCopy(oldData, newData, lastOldEnd, lastNewEnd, lenF); err != nil {
				return Header{}, err
			}
		}

		// Any unmatched gap between forward extension and backward anchor is INSERT.
		gapStart := lastNewEnd + lenF
		gapEnd := scan - lenB
		if gapEnd > gapStart {
			if err := pw.writeInsert(newData[gapStart:gapEnd]); err != nil {
				return Header{}, err
			}
		}

		// Emit the matched region itself (COPY for exact spans, DIFF for fuzzy tails).
		matchOldStart := candPos - lenB
		matchNewStart := scan - lenB
		matchLen := candLen + lenB

		// Greedily extend forward through brief mismatches (e.g. relocated ARM64 offsets).
		for matchOldStart+matchLen < len(oldData) && matchNewStart+matchLen < len(newData) {
			eq := matchLenForward(oldData, newData, matchOldStart+matchLen, matchNewStart+matchLen)
			if eq > 0 {
				matchLen += eq
				continue
			}
			// Peek ahead 32 bytes to bridge small changed fields without breaking the match.
			peekLen := 32
			if rem := len(oldData) - (matchOldStart + matchLen); rem < peekLen {
				peekLen = rem
			}
			if rem := len(newData) - (matchNewStart + matchLen); rem < peekLen {
				peekLen = rem
			}
			if peekLen >= 16 && fuzzyMatchAt(oldData, newData, matchOldStart+matchLen, matchNewStart+matchLen, peekLen) >= peekLen/2 {
				matchLen += peekLen
				continue
			}
			break
		}

		if err := pw.writeDiffOrCopy(oldData, newData, matchOldStart, matchNewStart, matchLen); err != nil {
			return Header{}, err
		}

		lastNewEnd = matchNewStart + matchLen
		lastOldEnd = matchOldStart + matchLen
		scan = lastNewEnd
	}

	if lastNewEnd < len(newData) {
		rem := len(newData) - lastNewEnd
		// If tail aligns with oldData, emit diff/copy; otherwise insert.
		if lastOldEnd+rem <= len(oldData) && fuzzyMatchAt(oldData, newData, lastOldEnd, lastNewEnd, rem) >= rem/2 {
			if err := pw.writeDiffOrCopy(oldData, newData, lastOldEnd, lastNewEnd, rem); err != nil {
				return Header{}, err
			}
		} else {
			if err := pw.writeInsert(newData[lastNewEnd:]); err != nil {
				return Header{}, err
			}
		}
	}

	if err := pw.bw.WriteByte(opEnd); err != nil {
		return Header{}, err
	}
	if err := pw.bw.Flush(); err != nil {
		return Header{}, err
	}
	if err := gz.Close(); err != nil {
		return Header{}, err
	}
	return hdr, nil
}

// GenerateFiles generates an LDP1 delta patch from oldPath -> newPath into patchPath.
func GenerateFiles(oldPath, newPath, patchPath string) (Stats, error) {
	oldData, err := os.ReadFile(oldPath)
	if err != nil {
		return Stats{}, err
	}
	newData, err := os.ReadFile(newPath)
	if err != nil {
		return Stats{}, err
	}

	tmpPath := patchPath + ".part"
	_ = os.Remove(tmpPath)
	f, err := os.Create(tmpPath)
	if err != nil {
		return Stats{}, err
	}

	hPatch := sha256.New()
	mw := io.MultiWriter(f, hPatch)
	hdr, genErr := Generate(oldData, newData, mw)
	closeErr := f.Close()
	if genErr != nil {
		_ = os.Remove(tmpPath)
		return Stats{}, genErr
	}
	if closeErr != nil {
		_ = os.Remove(tmpPath)
		return Stats{}, closeErr
	}
	if err := os.Rename(tmpPath, patchPath); err != nil {
		_ = os.Remove(tmpPath)
		return Stats{}, err
	}
	info, err := os.Stat(patchPath)
	if err != nil {
		return Stats{}, err
	}
	return Stats{
		BaseSize:     hdr.BaseSize,
		TargetSize:   hdr.TargetSize,
		PatchSize:    uint64(info.Size()),
		BaseSHA256:   fmt.Sprintf("%x", hdr.BaseSHA256),
		TargetSHA256: fmt.Sprintf("%x", hdr.TargetSHA256),
		PatchSHA256:  fmt.Sprintf("%x", hPatch.Sum(nil)),
	}, nil
}

// ApplyFiles reconstructs outPath from basePath and patchPath in streaming constant memory,
// strictly verifying both base and target SHA-256 checksums.
func ApplyFiles(basePath, patchPath, outPath string) error {
	baseFile, err := os.Open(basePath)
	if err != nil {
		return fmt.Errorf("open base file: %w", err)
	}
	defer baseFile.Close()

	patchFile, err := os.Open(patchPath)
	if err != nil {
		return fmt.Errorf("open patch file: %w", err)
	}
	defer patchFile.Close()

	hdr, err := ReadHeader(patchFile)
	if err != nil {
		return err
	}

	baseStat, err := baseFile.Stat()
	if err != nil {
		return err
	}
	if uint64(baseStat.Size()) != hdr.BaseSize {
		return fmt.Errorf("base size mismatch: got %d want %d", baseStat.Size(), hdr.BaseSize)
	}

	baseHash := sha256.New()
	if _, err := io.Copy(baseHash, baseFile); err != nil {
		return fmt.Errorf("hash base file: %w", err)
	}
	if !bytes.Equal(baseHash.Sum(nil), hdr.BaseSHA256[:]) {
		return errors.New("base SHA-256 mismatch")
	}

	gz, err := gzip.NewReader(patchFile)
	if err != nil {
		return fmt.Errorf("open patch gzip stream: %w", err)
	}
	defer gz.Close()

	br := bufio.NewReaderSize(gz, 256*1024)

	tmpOut := outPath + ".part"
	_ = os.Remove(tmpOut)
	outFile, err := os.Create(tmpOut)
	if err != nil {
		return fmt.Errorf("create output file: %w", err)
	}
	outHash := sha256.New()
	bw := bufio.NewWriterSize(io.MultiWriter(outFile, outHash), 256*1024)

	buf := make([]byte, 64*1024)
	diffBuf := make([]byte, 64*1024)
	var written uint64
	sawEnd := false

	fail := func(cause error) error {
		_ = outFile.Close()
		_ = os.Remove(tmpOut)
		return cause
	}

	for {
		op, err := br.ReadByte()
		if err != nil {
			if errors.Is(err, io.EOF) {
				return fail(errors.New("unexpected EOF before END sentinel"))
			}
			return fail(err)
		}
		if op == opEnd {
			sawEnd = true
			break
		}
		switch op {
		case opCopy:
			off, err := binary.ReadUvarint(br)
			if err != nil {
				return fail(fmt.Errorf("read copy offset: %w", err))
			}
			length, err := binary.ReadUvarint(br)
			if err != nil {
				return fail(fmt.Errorf("read copy length: %w", err))
			}
			if off > hdr.BaseSize || length > hdr.BaseSize-off {
				return fail(fmt.Errorf("copy out of bounds: off=%d len=%d base=%d", off, length, hdr.BaseSize))
			}
			for rem := length; rem > 0; {
				n := uint64(len(buf))
				if rem < n {
					n = rem
				}
				if _, err := baseFile.ReadAt(buf[:n], int64(off)); err != nil {
					return fail(fmt.Errorf("read base copy: %w", err))
				}
				if _, err := bw.Write(buf[:n]); err != nil {
					return fail(err)
				}
				off += n
				rem -= n
				written += n
			}

		case opInsert:
			length, err := binary.ReadUvarint(br)
			if err != nil {
				return fail(fmt.Errorf("read insert length: %w", err))
			}
			if length > hdr.TargetSize-written {
				return fail(fmt.Errorf("insert overflows target size"))
			}
			if _, err := io.CopyN(bw, br, int64(length)); err != nil {
				return fail(fmt.Errorf("copy insert payload: %w", err))
			}
			written += length

		case opDiff:
			off, err := binary.ReadUvarint(br)
			if err != nil {
				return fail(fmt.Errorf("read diff offset: %w", err))
			}
			length, err := binary.ReadUvarint(br)
			if err != nil {
				return fail(fmt.Errorf("read diff length: %w", err))
			}
			if off > hdr.BaseSize || length > hdr.BaseSize-off {
				return fail(fmt.Errorf("diff out of bounds: off=%d len=%d base=%d", off, length, hdr.BaseSize))
			}
			if length > hdr.TargetSize-written {
				return fail(fmt.Errorf("diff overflows target size"))
			}
			for rem := length; rem > 0; {
				n := uint64(len(buf))
				if rem < n {
					n = rem
				}
				if _, err := baseFile.ReadAt(buf[:n], int64(off)); err != nil {
					return fail(fmt.Errorf("read base diff: %w", err))
				}
				if _, err := io.ReadFull(br, diffBuf[:n]); err != nil {
					return fail(fmt.Errorf("read diff payload: %w", err))
				}
				for i := uint64(0); i < n; i++ {
					buf[i] += diffBuf[i]
				}
				if _, err := bw.Write(buf[:n]); err != nil {
					return fail(err)
				}
				off += n
				rem -= n
				written += n
			}

		default:
			return fail(fmt.Errorf("unknown delta opcode 0x%02x", op))
		}
	}

	if !sawEnd {
		return fail(errors.New("missing END sentinel"))
	}
	// Drain to EOF so gzip verifies the CRC32 and ISIZE trailer bytes.
	if _, err := br.ReadByte(); !errors.Is(err, io.EOF) {
		if err == nil {
			return fail(errors.New("unexpected trailing bytes after END sentinel"))
		}
		return fail(fmt.Errorf("corrupt patch trailer: %w", err))
	}
	if err := bw.Flush(); err != nil {
		return fail(err)
	}
	if err := outFile.Close(); err != nil {
		_ = os.Remove(tmpOut)
		return err
	}
	if written != hdr.TargetSize {
		_ = os.Remove(tmpOut)
		return fmt.Errorf("target size mismatch: got %d want %d", written, hdr.TargetSize)
	}
	if !bytes.Equal(outHash.Sum(nil), hdr.TargetSHA256[:]) {
		_ = os.Remove(tmpOut)
		return errors.New("target SHA-256 mismatch")
	}
	_ = os.Remove(outPath)
	return os.Rename(tmpOut, outPath)
}

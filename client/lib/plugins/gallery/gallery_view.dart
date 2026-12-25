import 'dart:io';
import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photo_manager_image_provider/photo_manager_image_provider.dart';
import '../../core/device_gallery_service.dart';
import '../../database/preferences_service.dart';
import '../../presentation/widgets/media_hub/photo_video_gallery/aves_viewer_screen.dart';
import '../../presentation/widgets/media_hub/photo_video_gallery/gallery_item.dart';
import '../../theme/app_skin_manager.dart';
import '../../theme/life_tokens.dart';
import '../../core/cloud_gallery_service.dart';

class GalleryView extends StatefulWidget {
  final String? albumId;
  final String? albumName;
  const GalleryView({super.key, this.albumId, this.albumName});

  @override
  State<GalleryView> createState() => _GalleryViewState();
}

class _GalleryViewState extends State<GalleryView> {
  final DeviceGalleryService _galleryService = DeviceGalleryService();
  List<GalleryItem> _items = [];
  Map<String, List<GalleryItem>> _groupedItems = {};
  bool _isLoading = true;
  bool _hasPermission = false;
  Set<String> _cloudAssetIds = {};
  
  String _sourceMode = 'local'; // 'local' or 'cloud'
  bool _isFolderView = false;
  
  // Filter states
  bool _filterFavorite = false;
  bool _filterVideos = false;
  bool _filterPhotos = false;

  void _toggleFolderView() {
    setState(() {
      _isFolderView = !_isFolderView;
    });
  }

  void _toggleFilter(String filterName) {
    setState(() {
      if (filterName == 'Favorite') _filterFavorite = !_filterFavorite;
      if (filterName == 'Videos') _filterVideos = !_filterVideos;
      if (filterName == 'Photos') _filterPhotos = !_filterPhotos;
      _applyFilters();
    });
  }

  void _applyFilters() {
    List<GalleryItem> filtered = _items;
    
    if (_filterFavorite) {
      final favs = PreferencesService.favoriteAssetIds.value;
      filtered = filtered.where((item) => favs.contains(item.id)).toList();
    }
    if (_filterVideos || _filterPhotos) {
      filtered = filtered.where((item) {
        if (_filterVideos && item.type == 'video') return true;
        if (_filterPhotos && item.type == 'photo') return true;
        return false;
      }).toList();
    }

    if (_sourceMode == 'cloud') {
      filtered = filtered.where((item) => _cloudAssetIds.contains(item.id)).toList();
    }

    setState(() {
      _groupedItems = DeviceGalleryService.groupByDate(filtered);
    });
  }

  // Pinch-to-zoom grid state
  int _crossAxisCount = 4;
  double _baseScaleFactor = 1.0;
  double _currentScaleFactor = 1.0;

  @override
  void initState() {
    super.initState();
    _loadMedia();
  }

  Future<void> _loadMedia() async {
    setState(() {
      _isLoading = true;
    });

    final hasPermission = await _galleryService.requestPermission();
    setState(() {
      _hasPermission = hasPermission;
    });

    if (hasPermission) {
      final initialItems = await _galleryService.fetchMediaPage(page: 0, albumId: widget.albumId);
      final cloudIds = await CloudGalleryService.fetchCloudAssetIds();
      
      setState(() {
        _items = initialItems;
        _cloudAssetIds = cloudIds;
        _isLoading = false;
        _applyFilters();
      });

      _loadRemainingMediaInBackground();
    } else {
      setState(() {
        _isLoading = false;
      });
    }
  }

  Future<void> _loadRemainingMediaInBackground() async {
    int page = 1;
    bool hasMore = true;
    while (hasMore) {
      if (!mounted) break;
      final moreItems = await _galleryService.fetchMediaPage(page: page, albumId: widget.albumId);
      if (moreItems.isEmpty) {
        hasMore = false;
        break;
      }
      
      if (mounted) {
        setState(() {
          _items.addAll(moreItems);
          _items.sort((a, b) => b.date.compareTo(a.date));
          _applyFilters();
        });
      }
      page++;
      await Future.delayed(const Duration(milliseconds: 50));
    }
  }

  // Raw pointer state for pinch zoom
  final Map<int, Offset> _activePointers = {};
  double _initialDistance = 0.0;

  void _onPointerDown(PointerDownEvent event) {
    _activePointers[event.pointer] = event.position;
    if (_activePointers.length == 2) {
      final points = _activePointers.values.toList();
      _initialDistance = (points[0] - points[1]).distance;
      _baseScaleFactor = _currentScaleFactor;
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_activePointers.containsKey(event.pointer)) {
      _activePointers[event.pointer] = event.position;
    }

    if (_activePointers.length == 2) {
      final points = _activePointers.values.toList();
      final distance = (points[0] - points[1]).distance;
      if (_initialDistance > 0) {
        final scale = distance / _initialDistance;
        _handleScale(scale);
      }
    }
  }

  void _onPointerUp(PointerEvent event) {
    _activePointers.remove(event.pointer);
  }

  void _handleScale(double scale) {
    setState(() {
      _currentScaleFactor = (_baseScaleFactor * scale).clamp(0.5, 3.0);
      
      if (_currentScaleFactor < 0.7) {
        _crossAxisCount = 6;
      } else if (_currentScaleFactor < 1.0) {
        _crossAxisCount = 5;
      } else if (_currentScaleFactor < 1.5) {
        _crossAxisCount = 4;
      } else if (_currentScaleFactor < 2.2) {
        _crossAxisCount = 3;
      } else {
        _crossAxisCount = 2;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final onAccent = LifeTokens.contrastOn(skin.accent);

    if (_isLoading) {
      return Center(child: CircularProgressIndicator(color: skin.accent));
    }

    if (!_hasPermission) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.photo_library_rounded, size: 60, color: skin.textMuted),
            const SizedBox(height: 16),
            Text(
              'Permission required to access device photos.',
              style: TextStyle(color: skin.fg),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _loadMedia,
              style: FilledButton.styleFrom(
                backgroundColor: skin.accent,
                foregroundColor: onAccent,
              ),
              child: const Text('Grant Permission'),
            ),
          ],
        ),
      );
    }

    if (_items.isEmpty && _sourceMode == 'local') {
      return Center(
        child: Text('No media found on device.', style: TextStyle(color: skin.textMuted)),
      );
    }

    final slivers = <Widget>[
      SliverAppBar(
        primary: false,
        toolbarHeight: 46,
        backgroundColor: skin.bg0,
        floating: true,
        pinned: false,
        title: SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'local', label: Text('Local'), icon: Icon(Icons.phone_android_rounded, size: 16)),
            ButtonSegment(value: 'cloud', label: Text('Cloud'), icon: Icon(Icons.cloud_outlined, size: 16)),
          ],
          selected: {_sourceMode},
          onSelectionChanged: (Set<String> newSelection) {
            setState(() {
              _sourceMode = newSelection.first;
              _applyFilters();
            });
          },
          style: SegmentedButton.styleFrom(
            backgroundColor: skin.bg1,
            foregroundColor: skin.fg,
            selectedForegroundColor: onAccent,
            selectedBackgroundColor: skin.accent,
            side: BorderSide(color: skin.fg.withValues(alpha: 0.12)),
          ),
        ),
        actions: [
          IconButton(
            icon: Icon(_isFolderView ? Icons.grid_view_rounded : Icons.folder_copy_outlined, color: skin.fg),
            onPressed: _toggleFolderView,
            tooltip: 'Toggle Folders',
          ),
          IconButton(
            icon: Icon(Icons.refresh_rounded, color: skin.textMuted),
            onPressed: _loadMedia,
            tooltip: 'Refresh Gallery',
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(46.0),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 6.0),
            child: Row(
              children: [
                _buildFilterChip('Favorite', Icons.favorite_rounded, skin.red, _filterFavorite, skin),
                const SizedBox(width: 8),
                _buildFilterChip('Videos', Icons.play_circle_filled_rounded, skin.blue, _filterVideos, skin),
                const SizedBox(width: 8),
                _buildFilterChip('Photos', Icons.image_rounded, skin.yellow, _filterPhotos, skin),
              ],
            ),
          ),
        ),
      )
    ];


      if (_isFolderView) {
      // Samsung Mobile Folder View
      slivers.add(
        SliverPadding(
          padding: const EdgeInsets.all(12.0),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              crossAxisSpacing: 12,
              mainAxisSpacing: 16,
              childAspectRatio: 0.85,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                final dateKey = _groupedItems.keys.elementAt(index);
                final groupItems = _groupedItems[dateKey]!;
                return _buildDateFolderCard(dateKey, groupItems);
              },
              childCount: _groupedItems.length,
            ),
          ),
        )
      );
    } else {
      // Flat Sticky Header View
      _groupedItems.forEach((dateKey, groupItems) {
        // Group Header
        slivers.add(
          SliverToBoxAdapter(
            child: Container(
              color: Colors.transparent,
              padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
              child: Text(
                dateKey,
                style: TextStyle(
                  color: skin.fg,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        );

        // Group Grid
        slivers.add(
          SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: _crossAxisCount,
              crossAxisSpacing: 2,
              mainAxisSpacing: 2,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                final item = groupItems[index];
                final globalIndex = _items.indexOf(item);
                final tag = 'gallery_hero_${item.id}';
                
                return GestureDetector(
                  onTap: () => Navigator.push(context, PageRouteBuilder(
                    transitionDuration: const Duration(milliseconds: 300),
                    pageBuilder: (_, __, ___) => AvesViewerScreen(
                      items: _items,
                      initialIndex: globalIndex,
                    ),
                  )),
                  child: Hero(
                    tag: tag,
                    child: _buildThumbnail(item),
                  ),
                );
              },
              childCount: groupItems.length,
            ),
          ),
        );
      });
    }

    return Listener(
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerUp,
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(),
        slivers: slivers,
      ),
    );
  }

  Widget _buildThumbnail(GalleryItem item) {
    final skin = context.skin;
    Widget imageWidget;
    if (item.assetEntity != null) {
      imageWidget = AssetEntityImage(
        item.assetEntity!,
        isOriginal: false,
        thumbnailSize: const ThumbnailSize.square(300),
        fit: BoxFit.cover,
      );
    } else {
      imageWidget = Image.file(
        File(item.pathOrUrl),
        fit: BoxFit.cover,
        cacheWidth: 300,
      );
    }

    return ValueListenableBuilder<List<String>>(
      valueListenable: PreferencesService.favoriteAssetIds,
      builder: (context, favorites, child) {
        final isFavorite = favorites.contains(item.id);
        return ClipRRect(
          borderRadius: BorderRadius.circular(4.0),
          child: Stack(
            fit: StackFit.expand,
            children: [
              imageWidget,
              if (_cloudAssetIds.contains(item.id))
                Positioned(
                  top: 4,
                  right: 4,
                  child: Icon(Icons.cloud_done_rounded, color: skin.green, size: 18),
                ),
              if (isFavorite)
                Positioned(
                  bottom: 4,
                  right: 4,
                  child: Icon(Icons.favorite_rounded, color: skin.red, size: 17),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFilterChip(String label, IconData icon, Color color, bool isActive, AppSkin skin) {
    return GestureDetector(
      onTap: () => _toggleFilter(label),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: BoxDecoration(
          color: isActive ? color.withValues(alpha: 0.18) : skin.bg1,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: isActive ? color : skin.fg.withValues(alpha: 0.12)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: isActive ? color : skin.textMuted),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: isActive ? color : skin.fg,
                fontWeight: FontWeight.w600,
                fontSize: 12.5,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDateFolderCard(String title, List<GalleryItem> items) {
    final skin = context.skin;
    final previews = items.take(4).toList();
    
    return GestureDetector(
      onTap: () {
        Navigator.push(context, MaterialPageRoute(
          builder: (context) => Scaffold(
            backgroundColor: skin.bg0,
            appBar: AppBar(
              backgroundColor: skin.bg0,
              title: Text(title, style: TextStyle(color: skin.fg)),
              iconTheme: IconThemeData(color: skin.fg),
            ),
            body: GridView.builder(
              padding: const EdgeInsets.all(2),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: _crossAxisCount,
                crossAxisSpacing: 2,
                mainAxisSpacing: 2,
              ),
              itemCount: items.length,
              itemBuilder: (context, index) {
                final item = items[index];
                return GestureDetector(
                  onTap: () => Navigator.push(context, PageRouteBuilder(
                    pageBuilder: (_, __, ___) => AvesViewerScreen(items: items, initialIndex: index),
                  )),
                  child: Hero(tag: 'folder_hero_${item.id}', child: _buildThumbnail(item)),
                );
              },
            ),
          )
        ));
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: skin.bg1,
                borderRadius: BorderRadius.circular(LifeTokens.r16),
                boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 4, offset: Offset(0, 2))],
              ),
              clipBehavior: Clip.antiAlias,
              child: previews.length >= 4 
                ? Column(
                    children: [
                      Expanded(child: Row(
                        children: [
                          Expanded(child: _buildThumbnail(previews[0])),
                          const SizedBox(width: 2),
                          Expanded(child: _buildThumbnail(previews[1])),
                        ]
                      )),
                      const SizedBox(height: 2),
                      Expanded(child: Row(
                        children: [
                          Expanded(child: _buildThumbnail(previews[2])),
                          const SizedBox(width: 2),
                          Expanded(child: _buildThumbnail(previews[3])),
                        ]
                      )),
                    ],
                  )
                : _buildThumbnail(previews[0]),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4.0),
            child: Text(
              title,
              style: TextStyle(color: skin.fg, fontWeight: FontWeight.bold, fontSize: 13.5),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4.0),
            child: Text(
              '${items.length} items',
              style: TextStyle(color: skin.textMuted, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}

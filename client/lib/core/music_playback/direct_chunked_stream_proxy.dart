export 'direct_chunked_stream_proxy_io.dart'
    if (dart.library.js_interop) 'direct_chunked_stream_proxy_web.dart'
    if (dart.library.html) 'direct_chunked_stream_proxy_web.dart';

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

typedef _Str = Pointer<Utf8>;

/// Returns null for an unavailable backend and an empty list for a valid query with no matches.
abstract interface class StrokeBackend {
  Future<Map<String, dynamic>?> query(Map<String, Object> request);
}

class NativeStrokeBackend implements StrokeBackend {
  final String root;
  const NativeStrokeBackend(this.root);

  @override
  Future<Map<String, dynamic>?> query(Map<String, Object> request) => _query(root, request);

  static Future<Map<String, dynamic>?> _query(String root, Map<String, Object> request) {
    return Isolate.run(() {
      try {
        final path = Platform.isAndroid
            ? 'libboxime_ffi.so'
            : '../rust/target/release/libboxime_ffi.so';
        final lib = DynamicLibrary.open(path);
        final query = lib.lookupFunction<_Str Function(_Str, _Str), _Str Function(_Str, _Str)>(
          'boxime_strokes_query',
        );
        final free = lib.lookupFunction<Void Function(_Str), void Function(_Str)>(
          'boxime_string_free',
        );
        return using((arena) {
          final result = query(
            root.toNativeUtf8(allocator: arena),
            jsonEncode(request).toNativeUtf8(allocator: arena),
          );
          if (result == nullptr) return null;
          try {
            return jsonDecode(result.toDartString()) as Map<String, dynamic>;
          } finally {
            free(result);
          }
        });
      } on ArgumentError {
        return null;
      } on FormatException {
        return null;
      }
    });
  }
}

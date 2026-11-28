import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Where Vizor ships delegate pictures: one lossless WebP per delegate
/// address, named after the address's canonical `sv1…` string. A picture
/// shows only for a delegate whose address Vizor's current signed list
/// names; any other delegate gets its identicon. Declare the folder in
/// `pubspec.yaml` with the first picture.
const kDelegatePictureDir = 'assets/images/delegates/';

/// The bundled delegate pictures, asset path by delegate address, read once
/// from the asset manifest.
final delegatePicturesProvider = FutureProvider<Map<String, String>>((
  ref,
) async {
  final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
  return {
    for (final path in manifest.listAssets())
      if (path.startsWith(kDelegatePictureDir) && path.endsWith('.webp'))
        path.substring(kDelegatePictureDir.length, path.length - 5): path,
  };
});

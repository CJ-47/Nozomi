import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;

class ArtworkService {
  static Future<Uint8List?> extractArtwork(String audioPath) async {
    try {
      final file = File(audioPath);
      if (!await file.exists()) return null;

      final ext = p.extension(audioPath).toLowerCase();
      Uint8List? embedded;

      if (ext == '.flac') {
        embedded = await _extractFlacArtwork(file);
      } else if (ext == '.mp3') {
        embedded = await _extractMp3Artwork(file);
      } else if (ext == '.m4a' || ext == '.mp4' || ext == '.aac') {
        embedded = await _extractMp4Artwork(file);
      }

      if (embedded != null && embedded.isNotEmpty) {
        return embedded;
      }

      return await _findSidecarArtwork(audioPath);
    } catch (_) {
      return null;
    }
  }

  static Future<Uint8List?> _extractFlacArtwork(File file) async {
    final raf = await file.open();
    try {
      final magic = await raf.read(4);
      if (magic.length < 4 ||
          magic[0] != 0x66 || // f
          magic[1] != 0x4C || // L
          magic[2] != 0x61 || // a
          magic[3] != 0x43) {
        return null;
      }

      bool isLast = false;
      while (!isLast) {
        final header = await raf.read(4);
        if (header.length < 4) break;

        isLast = (header[0] & 0x80) != 0;
        final blockType = header[0] & 0x7F;
        final blockLength = (header[1] << 16) | (header[2] << 8) | header[3];

        if (blockType == 6 && blockLength > 32 && blockLength < 25 * 1024 * 1024) {
          final block = await raf.read(blockLength);
          if (block.length < blockLength) return null;
          return _parseFlacPictureBlock(block);
        } else {
          await raf.setPosition(await raf.position() + blockLength);
        }
      }
      return null;
    } finally {
      await raf.close();
    }
  }

  static Uint8List? _parseFlacPictureBlock(Uint8List block) {
    final bd = ByteData.sublistView(block);
    var offset = 0;

    if (offset + 4 > block.length) return null;
    offset += 4; // picture type

    if (offset + 4 > block.length) return null;
    final mimeLen = bd.getUint32(offset);
    offset += 4 + mimeLen;

    if (offset + 4 > block.length) return null;
    final descLen = bd.getUint32(offset);
    offset += 4 + descLen;

    // width (4) + height (4) + colorDepth (4) + indexedColors (4)
    offset += 16;

    if (offset + 4 > block.length) return null;
    final dataLen = bd.getUint32(offset);
    offset += 4;

    if (dataLen <= 0 || offset + dataLen > block.length) return null;
    return Uint8List.sublistView(block, offset, offset + dataLen);
  }

  static Future<Uint8List?> _extractMp3Artwork(File file) async {
    final raf = await file.open();
    try {
      final header = await raf.read(10);
      if (header.length < 10 ||
          header[0] != 0x49 || // I
          header[1] != 0x44 || // D
          header[2] != 0x33) {
        return null;
      }

      final majorVersion = header[3];
      final tagSize = _decodeSynchsafe(header, 6);
      if (tagSize <= 0 || tagSize > 25 * 1024 * 1024) return null;

      final tagBytes = await raf.read(tagSize);
      if (tagBytes.isEmpty) return null;

      var offset = 0;
      // Skip extended header if bit 6 is set
      if ((header[5] & 0x40) != 0 && tagBytes.length >= 4) {
        final extSize = majorVersion == 4
            ? _decodeSynchsafe(tagBytes, 0)
            : ByteData.sublistView(tagBytes).getUint32(0);
        offset += extSize;
      }

      final isV22 = majorVersion == 2;
      final frameHeaderSize = isV22 ? 6 : 10;

      while (offset + frameHeaderSize <= tagBytes.length) {
        final idBytes = tagBytes.sublist(offset, offset + (isV22 ? 3 : 4));
        if (idBytes[0] == 0) break; // Padding

        final frameId = String.fromCharCodes(idBytes);
        final frameSize = isV22
            ? (tagBytes[offset + 3] << 16) |
                (tagBytes[offset + 4] << 8) |
                tagBytes[offset + 5]
            : (majorVersion == 4
                ? _decodeSynchsafe(tagBytes, offset + 4)
                : ByteData.sublistView(tagBytes).getUint32(offset + 4));

        offset += frameHeaderSize;
        if (frameSize <= 0 || offset + frameSize > tagBytes.length) break;

        if (frameId == 'APIC' || frameId == 'PIC') {
          final framePayload =
              Uint8List.sublistView(tagBytes, offset, offset + frameSize);
          final imageBytes = _extractImageSignature(framePayload);
          if (imageBytes != null) return imageBytes;
        }

        offset += frameSize;
      }
      return null;
    } finally {
      await raf.close();
    }
  }

  static Future<Uint8List?> _extractMp4Artwork(File file) async {
    final raf = await file.open();
    try {
      final length = await raf.length();
      return await _findMp4CovrAtom(raf, 0, length);
    } finally {
      await raf.close();
    }
  }

  static Future<Uint8List?> _findMp4CovrAtom(
    RandomAccessFile raf,
    int start,
    int end,
  ) async {
    var pos = start;
    const containerAtoms = {'moov', 'udta', 'meta', 'ilst'};

    while (pos + 8 <= end) {
      await raf.setPosition(pos);
      final hdr = await raf.read(8);
      if (hdr.length < 8) break;

      var size = ByteData.sublistView(hdr).getUint32(0);
      final type = String.fromCharCodes(hdr.sublist(4, 8));
      var headerLen = 8;

      if (size == 1 && pos + 16 <= end) {
        final ext = await raf.read(8);
        if (ext.length < 8) break;
        size = ByteData.sublistView(ext).getUint64(0);
        headerLen = 16;
      } else if (size == 0) {
        size = end - pos;
      }

      if (size < headerLen || pos + size > end) break;

      if (type == 'covr') {
        final covrEnd = pos + size;
        var childPos = pos + headerLen;
        while (childPos + 16 <= covrEnd) {
          await raf.setPosition(childPos);
          final dataHdr = await raf.read(16);
          if (dataHdr.length < 16) break;
          final dataSize = ByteData.sublistView(dataHdr).getUint32(0);
          final dataType = String.fromCharCodes(dataHdr.sublist(4, 8));
          if (dataSize < 16 || childPos + dataSize > covrEnd) break;
          if (dataType == 'data') {
            final payloadLen = dataSize - 16;
            if (payloadLen > 0 && payloadLen < 25 * 1024 * 1024) {
              return await raf.read(payloadLen);
            }
          }
          childPos += dataSize;
        }
      } else if (containerAtoms.contains(type)) {
        // 'meta' has a 4-byte version/flags header before its child atoms.
        final childStart = type == 'meta' ? pos + headerLen + 4 : pos + headerLen;
        final found = await _findMp4CovrAtom(raf, childStart, pos + size);
        if (found != null) return found;
      }

      pos += size;
    }
    return null;
  }

  static Future<Uint8List?> _findSidecarArtwork(String audioPath) async {
    final dir = p.dirname(audioPath);
    final baseName = p.basenameWithoutExtension(audioPath);
    final candidates = [
      '$baseName.jpg',
      '$baseName.jpeg',
      '$baseName.png',
      '$baseName.webp',
      'cover.jpg',
      'cover.jpeg',
      'cover.png',
      'folder.jpg',
      'folder.png',
      'artwork.jpg',
      'artwork.png',
    ];

    for (final name in candidates) {
      final candidate = File(p.join(dir, name));
      if (await candidate.exists()) {
        return await candidate.readAsBytes();
      }
    }
    return null;
  }

  static int _decodeSynchsafe(Uint8List bytes, int offset) {
    return ((bytes[offset] & 0x7F) << 21) |
        ((bytes[offset + 1] & 0x7F) << 14) |
        ((bytes[offset + 2] & 0x7F) << 7) |
        (bytes[offset + 3] & 0x7F);
  }

  static Uint8List? _extractImageSignature(Uint8List payload) {
    // Look for JPEG (FF D8 FF) or PNG (89 50 4E 47 0D 0A 1A 0A)
    for (var i = 0; i + 8 <= payload.length; i++) {
      if (payload[i] == 0xFF &&
          payload[i + 1] == 0xD8 &&
          payload[i + 2] == 0xFF) {
        return Uint8List.sublistView(payload, i);
      }
      if (payload[i] == 0x89 &&
          payload[i + 1] == 0x50 &&
          payload[i + 2] == 0x4E &&
          payload[i + 3] == 0x47 &&
          payload[i + 4] == 0x0D &&
          payload[i + 5] == 0x0A &&
          payload[i + 6] == 0x1A &&
          payload[i + 7] == 0x0A) {
        return Uint8List.sublistView(payload, i);
      }
    }
    return null;
  }
}

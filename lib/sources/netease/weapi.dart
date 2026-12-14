import 'dart:convert';

import 'package:rose_ext/rose_ext.dart';

/// 网易云音乐 weapi 加密实现（见 07-media-station.md 第 4.1 节）。
abstract final class NeteaseWeapi {
  static const String presetKey = '0CoJUm6Qyw8W8jud';
  static const String iv = '0102030405060708';
  static const String modulus =
      '00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725'
      '152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312'
      'ecbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424'
      'd813cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7';
  static const String exponent = '010001';

  static const String _alphabet =
      '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';

  /// 生成 16 位随机字母数字 `secKey`。
  static String generateSecKey(CryptoHost crypto) {
    final bytes = crypto.randomBytes(16);
    final buf = StringBuffer();
    for (var i = 0; i < 16; i++) {
      buf.write(_alphabet[bytes[i] % _alphabet.length]);
    }
    return buf.toString();
  }

  /// 对 JSON 载荷执行两轮 AES-128-CBC + 无填充 RSA 模幂，返回 `{params, encSecKey}`。
  ///
  /// [fixedSecKey] 仅用于测试已知向量，为空时随机生成 16 字节密钥。
  static Future<Map<String, String>> encrypt(
    Map<String, Object?> payload,
    CryptoHost crypto, {
    String? fixedSecKey,
  }) async {
    final jsonText = jsonEncode(payload);
    final secKey = (fixedSecKey != null && fixedSecKey.length == 16)
        ? fixedSecKey
        : generateSecKey(crypto);

    final ivBytes = utf8.encode(iv);
    final firstCipher = await crypto.aesCbcEncrypt(
      utf8.encode(presetKey),
      ivBytes,
      utf8.encode(jsonText),
    );
    final firstBase64 = base64Encode(firstCipher);

    final secondCipher = await crypto.aesCbcEncrypt(
      utf8.encode(secKey),
      ivBytes,
      utf8.encode(firstBase64),
    );
    final params = base64Encode(secondCipher);

    final reversedHex = _reverseToHex(utf8.encode(secKey));
    final rawEncSecKey = crypto.modPowHex(reversedHex, exponent, modulus);
    final encSecKey = rawEncSecKey.toLowerCase().padLeft(256, '0');

    return <String, String>{
      'params': params,
      'encSecKey': encSecKey,
    };
  }

  /// 将 `{params, encSecKey}` 编码为 `application/x-www-form-urlencoded` 表单正文。
  static String encodeFormBody(Map<String, String> fields) {
    final p = Uri.encodeQueryComponent(fields['params'] ?? '');
    final k = Uri.encodeQueryComponent(fields['encSecKey'] ?? '');
    return 'params=$p&encSecKey=$k';
  }

  static String _reverseToHex(List<int> bytes) {
    final buf = StringBuffer();
    for (var i = bytes.length - 1; i >= 0; i--) {
      final b = bytes[i] & 0xFF;
      if (b < 16) buf.write('0');
      buf.write(b.toRadixString(16));
    }
    return buf.toString();
  }
}

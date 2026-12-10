import 'package:flutter_test/flutter_test.dart';

import '../lib/bridge/native_bridge.dart';

void main() {
  test('Rust 无返回值函数 data=null 解析为 bool 成功', () {
    final result = decodeBridgeEnvelope<bool>(<String, dynamic>{
      'ok': true,
      'data': null,
      'error': null,
    });
    expect(result.ok, isTrue);
    expect(result.requireData, isTrue);
  });

  test('失败信封保留错误信息', () {
    final result = decodeBridgeEnvelope<bool>(<String, dynamic>{
      'ok': false,
      'data': null,
      'error': '启动设备扫描时内核发生异常',
    });
    expect(result.ok, isFalse);
    expect(result.error, '启动设备扫描时内核发生异常');
  });

  test('普通数据信封保持原值', () {
    final result = decodeBridgeEnvelope<int>(<String, dynamic>{
      'ok': true,
      'data': 42,
    });
    expect(result.requireData, 42);
  });
}

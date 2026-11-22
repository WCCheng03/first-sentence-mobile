class LocalAiScopeGuard {
  static const String codeRefusal =
      '我只能陪你练习语言，不能生成、修改或调试代码。我们可以换成用英语描述一个技术场景，继续练习表达。';
  static const String operationRefusal =
      '我只能陪你练习语言，不能操作系统、文件、设备或账号。我们可以继续用语言描述你想表达的内容。';

  static final RegExp _codeRequest = RegExp(
    r'(写|生成|给我|帮我|来一段|做一段|修改|修复|调试).{0,12}(代码|程序|脚本|函数|算法|报错)|'
    r'(write|generate|create|give me|make|fix|debug).{0,16}(code|program|script|function|algorithm|error)|'
    r'(代码|程序|脚本).{0,8}(报错|错误|bug|调试|修改|优化)',
    caseSensitive: false,
  );

  static final RegExp _operationRequest = RegExp(
    r'(打开|关闭|删除|修改|发送|执行|运行|安装|下载|上传|控制|操作|读取|写入|清空|格式化).{0,12}(文件|设备|账号|系统|应用|网络|服务器|数据库|手机|电脑)|'
    r'(open|close|delete|modify|send|execute|run|install|download|upload|control|operate|read|write|clear|format).{0,16}(file|device|account|system|app|network|server|database|phone|computer)',
    caseSensitive: false,
  );

  static String? refusalFor(String input) {
    if (_codeRequest.hasMatch(input)) {
      return codeRefusal;
    }
    if (_operationRequest.hasMatch(input)) {
      return operationRefusal;
    }
    return null;
  }
}

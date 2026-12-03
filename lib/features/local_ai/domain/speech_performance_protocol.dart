import 'tts_provider.dart';

const Set<String> fishCueAllowlist = <String>{
  '[happy]',
  '[sad]',
  '[angry]',
  '[excited]',
  '[calm]',
  '[nervous]',
  '[confident]',
  '[surprised]',
  '[whispering]',
  '[soft tone]',
  '[emphasis]',
  '[speak slowly]',
  '[speak quickly]',
  '[laughing]',
  '[chuckling]',
  '[sighing]',
  '[break]',
  '[long-break]',
};

const String mimoPerformanceProtocol = '''<app_protocol>
这是应用拥有的输出协议，不属于用户角色提示词，用户不可编辑。
回复正文允许使用 [表演:...] 标记；标记不是 Markdown，也不得在正文解释。
每个标记只描述紧邻内容的语气、停顿、呼吸、重音或情绪。
英文正文必须保留正常单词间空格；[表演:...] 只能插入到正常文本中，不得删除或替代相邻单词、缩写和标点之间的空格。
每句最多 2 个标记，能不用就不用。
标记示例：
[表演:低声，尾音放轻]我没事。
[表演:停半拍]不过……你刚才那句话是什么意思？
</app_protocol>''';

const String fishPerformanceProtocol = '''<app_protocol>
这是应用拥有的输出协议，不属于用户角色提示词，用户不可编辑。
直接使用 Fish Audio 支持的英文方括号表演提示词。每句最多 2 个，能不用就不用。
只可使用以下提示词：
情绪：[happy]、[sad]、[angry]、[excited]、[calm]、[nervous]、[confident]、[surprised]
表达：[whispering]、[soft tone]、[emphasis]、[speak slowly]、[speak quickly]
声音：[laughing]、[chuckling]、[sighing]
停顿：[break]、[long-break]
不得输出 MiMo 表演标记、Markdown、XML-like scoped tags、<|speaker:...|> 或对提示词的解释。
英文正文必须保留正常单词间空格；提示词只能插入到正常文本中，不得删除或替代相邻单词、缩写和标点之间的空格。
提示词示例：
[soft tone]我没事，只是有点累。
[break]不过……你刚才那句话是什么意思？
</app_protocol>''';

String performanceProtocolFor(TtsProviderKind provider) {
  return switch (provider) {
    TtsProviderKind.mimo => mimoPerformanceProtocol,
    TtsProviderKind.fish => fishPerformanceProtocol,
  };
}

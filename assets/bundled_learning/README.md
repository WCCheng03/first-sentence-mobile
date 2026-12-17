# 内置学习资源

本目录存放随应用分发的内置英语学习资料。源文件来自
[WCCheng03/sqlite-lean](https://github.com/WCCheng03/sqlite-lean)，应用启动时会检查缺失的内置资源并写入本机数据库，使用 `builtin.` 前缀作为保留 ID。

数据库的 `questions_json` 均为 `[]`。应用安装内置资源时按词条确定性生成选择题、默写和填空题，下表为生成后的数量。

`distractors-v1.json` 保存预先算好的选择题干扰项索引，应用通过数据库的 SHA-256 匹配索引。更新词库文件或干扰项排序规则后，在仓库根目录运行 `flutter test scripts/generate_bundled_distractors_test.dart` 重新生成索引。

| 文件 | 应用内 ID | 内容 | 词数 | 题数（应用生成） | SHA-256 |
| --- | --- | --- | ---: | ---: | --- |
| `pep_grade3_upper.db` | `builtin.en.pep_grade3_upper` | 人教版三年级起点三年级上 | 64 | 192 | `6fca30aaecab1dff9e53dea8e27d99ef5c1893b0d9cbe98e31522035be586138` |
| `new_concept_1.db` | `builtin.en.new_concept_1` | 新概念英语第一册（新版） | 865 | 2595 | `222ba22b820764894e065912a4ffd84a10532c86d5434d200ce500e3c5b10000` |
| `gaokao_core_688.db` | `builtin.en.gaokao_core_688` | 高考历年真题核心高频688 | 689 | 2067 | `493a8ddcd40efc293e5c9d300cf9f0677837932685a1b8f6fdb868d6e9e31a2a` |
| `cet4_high_frequency.db` | `builtin.en.cet4_high_frequency` | 四级高频词汇2000 | 1101 | 3303 | `a3531706693219710aac2b9c0a6ddc96aa1d9a32d2e2bddb9bfcc6b34c00fa6f` |
| `cet6_portable.db` | `builtin.en.cet6_portable` | 六级词汇便携版 | 2490 | 7470 | `3f52cbebc83c9b8c2e335a7007e2d36f3ab544a474c312e92d17633e28e193ed` |
| `ielts_true_vocabulary_5.db` | `builtin.en.ielts_true_vocabulary_5` | 雅思真词汇（第5版） | 2354 | 7062 | `0c515e5fe0cc25f59b553bff85f12f1371de00d98a642c53f42e1011a8192b41` |
| `toefl_ibt_category.db` | `builtin.en.toefl_ibt_category` | 新托福iBT词汇分类突破 | 1978 | 5934 | `7baa129e889af985b80a467af3ca97d73fa9b91d3d2807915ea1381c634930ea` |

## 选择原则

- 覆盖入门、系统基础、高考、大学四六级、雅思和托福等常见目标。
- 优先选择体积可控、词条数量适中、释义完整的资料包。
- 内置资料允许用户删除；删除状态会被记录，避免下次启动自动装回。
- 启动时会补齐尚未删除的内置资源，不修改现有学习计划、资料选择或学习进度；删除后可在数据管理页恢复。

## 许可与来源

- 数据内容：Apache-2.0，见 `LICENSE-DICTIONARYDATA.txt`。
- 修改与上游说明：见 `DATA_NOTICE.md` 和 `provenance.json`。
- 应用内说明与第三方声明分别见 `lib/features/home/presentation/feature_guide_screen.dart` 和根目录 `THIRD_PARTY_NOTICES.md`。

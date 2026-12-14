# 内置学习资源

本目录存放随应用分发的内置英语学习资料。源文件来自
[WCCheng03/sqlite-lean](https://github.com/WCCheng03/sqlite-lean)，应用启动时会检查缺失的内置资源并写入本机数据库，使用 `builtin.` 前缀作为保留 ID。

| 文件 | 应用内 ID | 内容 | 词数 | 题数 | SHA-256 |
| --- | --- | --- | ---: | ---: | --- |
| `pep_grade3_upper.db` | `builtin.en.pep_grade3_upper` | 人教版三年级起点三年级上 | 64 | 192 | `847179340d1e7bc715cf8211107084f4a5f353da0b1238aecfb106b4466148f5` |
| `new_concept_1.db` | `builtin.en.new_concept_1` | 新概念英语第一册（新版） | 865 | 2595 | `8b94cb77771014e9f7a105e50b36b0031f23f70e19eaa74e5606748478d43750` |
| `gaokao_core_688.db` | `builtin.en.gaokao_core_688` | 高考历年真题核心高频688 | 689 | 2067 | `fd80b43e3e4705ec19c3b7d1a77d739a41a27b5734a30feaf926c604305c2105` |
| `cet4_high_frequency.db` | `builtin.en.cet4_high_frequency` | 四级高频词汇2000 | 1101 | 3303 | `cd5a24857e27567181a2702d17f262359ccf4ad04d1058e6d9ad565b691d5543` |
| `cet6_portable.db` | `builtin.en.cet6_portable` | 六级词汇便携版 | 2490 | 7470 | `cb51bc66278b8b0ee8f359fe0958a4890c5d55a8b4ea5b4930d900263b09b963` |
| `ielts_true_vocabulary_5.db` | `builtin.en.ielts_true_vocabulary_5` | 雅思真词汇（第5版） | 2354 | 7062 | `dddb579825142c45d6da0aa671b43cf6002c0890e1d4ebeeff1bca948ffdfe0c` |
| `toefl_ibt_category.db` | `builtin.en.toefl_ibt_category` | 新托福iBT词汇分类突破 | 1978 | 5934 | `b470c7a36313c317d363a66f81451f59724f7cc66fd346e98f26bccd9c38fef5` |

## 选择原则

- 覆盖入门、系统基础、高考、大学四六级、雅思和托福等常见目标。
- 优先选择体积可控、词条数量适中、题目完整的资料包。
- 内置资料允许用户删除；删除状态会被记录，避免下次启动自动装回。
- 启动时会补齐尚未删除的内置资源，不修改现有学习计划、资料选择或学习进度；删除后可在数据管理页恢复。

## 许可与来源

- 数据内容：Apache-2.0，见 `LICENSE-DICTIONARYDATA.txt`。
- 修改与上游说明：见 `DATA_NOTICE.md` 和 `provenance.json`。
- 应用内说明与第三方声明分别见 `lib/features/home/presentation/feature_guide_screen.dart` 和根目录 `THIRD_PARTY_NOTICES.md`。

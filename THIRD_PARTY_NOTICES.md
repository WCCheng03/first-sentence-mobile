# 第三方声明

本项目依据 [MIT License](LICENSE) 发布。下列依赖的版本来自 `pubspec.lock`，许可证根据其发布包内附带的 LICENSE 文件归类；完整许可证文本以各依赖发布包和对应版本页面为准。

- MIT：<https://opensource.org/license/mit>
- BSD-2-Clause：<https://opensource.org/license/bsd-2-clause>
- BSD-3-Clause：<https://opensource.org/license/bsd-3-clause>
- Apache-2.0：<https://www.apache.org/licenses/LICENSE-2.0>
- MPL-2.0：<https://www.mozilla.org/MPL/2.0/>
- BSL-1.0：<https://www.boost.org/LICENSE_1_0.txt>

## 内置学习资料

内置英语学习资料来自 [sqlite-lean](https://github.com/WCCheng03/sqlite-lean)，数据内容按 Apache-2.0 许可证提供。数据库不存储题目，题目由应用安装时按词条生成。当前随应用分发的资料包为：

| 内置文件 | 原始资料 | 词数 | 题数（应用生成） |
| --- | --- | ---: | ---: |
| `pep_grade3_upper.db` | 人教版三年级起点三年级上 | 64 | 192 |
| `new_concept_1.db` | 新概念英语第一册（新版） | 865 | 2595 |
| `gaokao_core_688.db` | 高考历年真题核心高频688 | 689 | 2067 |
| `cet4_high_frequency.db` | 四级高频词汇2000 | 1101 | 3303 |
| `cet6_portable.db` | 六级词汇便携版 | 2490 | 7470 |
| `ielts_true_vocabulary_5.db` | 雅思真词汇（第5版） | 2354 | 7062 |
| `toefl_ibt_category.db` | 新托福iBT词汇分类突破 | 1978 | 5934 |

上游数据说明、修改内容和许可证全文随应用资源位于 `assets/bundled_learning/`：

- `DATA_NOTICE.md`
- `provenance.json`
- `LICENSE-DICTIONARYDATA.txt`

资料包中的出版社名称与版次信息仅用于署名和溯源，不构成对任何商标或品牌权利的授权许可。

Flutter SDK、Dart SDK 及其内置库按 Google 发布的 BSD-3-Clause 许可证使用。品牌字标使用 Noto Sans SC Variable Semibold 转曲生成；字体依 SIL Open Font License 1.1 授权，字体文件未随本项目分发。

## Android 运行时依赖

| 组件 | 版本 | 许可证 |
| --- | --- | --- |
| AndroidX / Jetpack | 由 Flutter 插件解析 | Apache-2.0 |
| Android Gradle Plugin / Kotlin | 构建工具版本 | Apache-2.0 |
| Google Guava | 33.8.0-android | Apache-2.0 |
| PDFBox Android (`com.tom-roush`) | 2.0.27.0 | Apache-2.0 |
| Bouncy Castle `bcprov` / `bcpkix` / `bcutil` | 1.87 | MIT |
| OpenJPEG（PDFBox Android 原生组件） | PDFBox Android 随附 | BSD-2-Clause |
| desugar_jdk_libs | 2.1.4 | GPL-2.0 with Classpath Exception |

Android 原生依赖的完整许可证文本以上游构件内附带的 LICENSE / NOTICE 文件为准。

## Dart / Flutter 包

| 包 | 版本 | 许可证 |
| --- | --- | --- |
| _fe_analyzer_shared | 111.0.0 | BSD-3-Clause |
| analyzer | 14.7.0 | BSD-3-Clause |
| android_file_picker | 2.2.2 | MIT |
| args | 2.7.0 | BSD-3-Clause |
| async | 2.13.1 | BSD-3-Clause |
| audio_session | 0.2.4 | MIT |
| boolean_selector | 2.1.2 | BSD-3-Clause |
| build | 5.0.0 | BSD-3-Clause |
| build_config | 1.4.0 | BSD-3-Clause |
| build_daemon | 4.1.7 | BSD-3-Clause |
| build_runner | 2.17.1 | BSD-3-Clause |
| built_collection | 6.0.0 | BSD-3-Clause |
| built_value | 8.13.1 | BSD-3-Clause |
| characters | 1.4.1 | BSD-3-Clause |
| charcode | 1.4.0 | BSD-3-Clause |
| checked_yaml | 2.0.4 | BSD-3-Clause |
| cli_util | 0.6.2 | BSD-3-Clause |
| clock | 1.1.3 | Apache-2.0 |
| code_assets | 2.2.0 | BSD-3-Clause |
| collection | 1.19.1 | BSD-3-Clause |
| convert | 3.1.2 | BSD-3-Clause |
| cross_file | 0.3.5+5 | BSD-3-Clause |
| crypto | 3.0.8 | BSD-3-Clause |
| cryptography | 2.9.0 | Apache-2.0 |
| dart_style | 3.1.14 | BSD-3-Clause |
| dbus | 0.8.1 | MPL-2.0 |
| dio | 5.11.1 | MIT |
| dio_web_adapter | 2.2.2 | MIT |
| drift | 2.35.4 | MIT |
| drift_dev | 2.35.3 | MIT |
| english_words | 4.0.0 | MIT |
| fake_async | 1.3.3 | Apache-2.0 |
| ffi | 2.2.0 | BSD-3-Clause |
| ffi_leak_tracker | 0.1.2 | BSD-3-Clause |
| file | 7.0.1 | BSD-3-Clause |
| file_picker | 13.4.1 | MIT |
| file_picker_darwin | 2.5.2 | MIT |
| file_picker_linux | 2.0.5 | MIT |
| file_picker_platform_interface | 4.3.0 | MIT |
| file_picker_web | 4.2.2 | MIT |
| fixnum | 1.1.1 | BSD-3-Clause |
| flutter_foreground_task | 11.0.3 | MIT |
| flutter_lints | 5.0.0 | BSD-3-Clause |
| flutter_riverpod | 2.6.1 | MIT |
| flutter_secure_storage | 11.2.0 | BSD-3-Clause |
| flutter_secure_storage_darwin | 0.4.3 | BSD-3-Clause |
| flutter_secure_storage_linux | 3.0.3 | BSD-3-Clause |
| flutter_secure_storage_platform_interface | 2.1.1 | BSD-3-Clause |
| flutter_secure_storage_web | 2.1.1 | BSD-3-Clause |
| flutter_secure_storage_windows | 4.2.2 | BSD-3-Clause |
| fsrs | 2.0.1 | MIT |
| glob | 2.2.0 | BSD-3-Clause |
| go_router | 14.8.1 | BSD-3-Clause |
| graphs | 2.3.2 | BSD-3-Clause |
| hooks | 2.2.0 | BSD-3-Clause |
| http | 1.6.0 | BSD-3-Clause |
| http_multi_server | 3.2.3 | BSD-3-Clause |
| http_parser | 4.1.2 | BSD-3-Clause |
| io | 1.1.0 | BSD-3-Clause |
| jni | 1.2.1 | BSD-3-Clause |
| jni_flutter | 1.1.0 | BSD-3-Clause |
| jni_util | 1.0.0 | BSD-3-Clause |
| json_annotation | 4.12.0 | BSD-3-Clause |
| json_schema | 5.2.2 | BSL-1.0 |
| just_audio | 0.10.6 | Apache-2.0 |
| just_audio_platform_interface | 4.6.0 | MIT |
| just_audio_web | 0.4.16 | MIT |
| leak_tracker | 11.0.2 | BSD-3-Clause |
| leak_tracker_flutter_testing | 3.0.10 | BSD-3-Clause |
| leak_tracker_testing | 3.0.2 | BSD-3-Clause |
| lints | 5.1.1 | BSD-3-Clause |
| logging | 1.3.0 | BSD-3-Clause |
| matcher | 0.12.20 | BSD-3-Clause |
| material_color_utilities | 0.13.0 | Apache-2.0 |
| meta | 1.19.0 | BSD-3-Clause |
| mime | 2.1.0 | BSD-3-Clause |
| native_toolchain_c | 0.19.6 | BSD-3-Clause |
| objective_c | 9.6.4 | BSD-3-Clause |
| package_config | 3.0.0 | BSD-3-Clause |
| path | 1.9.1 | BSD-3-Clause |
| path_provider | 2.1.6 | BSD-3-Clause |
| path_provider_android | 2.3.1 | BSD-3-Clause |
| path_provider_foundation | 2.6.0 | BSD-3-Clause |
| path_provider_linux | 2.2.2 | BSD-3-Clause |
| path_provider_platform_interface | 2.1.3 | BSD-3-Clause |
| path_provider_windows | 2.3.0 | BSD-3-Clause |
| petitparser | 7.1.0 | MIT |
| platform | 3.2.0 | BSD-3-Clause |
| plugin_platform_interface | 2.1.8 | BSD-3-Clause |
| pool | 1.5.3 | BSD-3-Clause |
| process | 5.0.6 | BSD-3-Clause |
| pub_semver | 2.2.1 | BSD-3-Clause |
| pubspec_parse | 1.7.0 | BSD-3-Clause |
| quiver | 3.2.2 | Apache-2.0 |
| recase | 4.1.0 | BSD-2-Clause |
| record | 7.2.0 | BSD-3-Clause |
| record_android | 2.3.0 | BSD-3-Clause |
| record_darwin | 2.0.0 | BSD-3-Clause |
| record_linux | 2.2.0 | BSD-3-Clause |
| record_platform_interface | 2.2.0 | BSD-3-Clause |
| record_use | 1.1.1 | BSD-3-Clause |
| record_web | 2.2.0 | BSD-3-Clause |
| record_windows | 2.4.0 | BSD-3-Clause |
| rfc_6901 | 0.2.1 | MIT |
| riverpod | 2.6.1 | MIT |
| rxdart | 0.28.0 | Apache-2.0 |
| share_plus | 13.3.1 | BSD-3-Clause |
| share_plus_platform_interface | 7.2.0 | BSD-3-Clause |
| shared_preferences | 2.5.6 | BSD-3-Clause |
| shared_preferences_android | 2.5.5 | BSD-3-Clause |
| shared_preferences_foundation | 2.6.2 | BSD-3-Clause |
| shared_preferences_linux | 2.4.1 | BSD-3-Clause |
| shared_preferences_platform_interface | 2.4.2 | BSD-3-Clause |
| shared_preferences_web | 2.4.3 | BSD-3-Clause |
| shared_preferences_windows | 2.4.1 | BSD-3-Clause |
| shelf | 1.4.3 | BSD-3-Clause |
| shelf_web_socket | 3.0.0 | BSD-3-Clause |
| source_gen | 4.3.1 | BSD-3-Clause |
| source_span | 1.10.2 | BSD-3-Clause |
| sqlite3 | 3.8.0 | MIT |
| sqlparser | 0.45.1 | MIT |
| stack_trace | 1.12.2 | BSD-3-Clause |
| state_notifier | 1.0.0 | MIT |
| stream_channel | 2.1.4 | BSD-3-Clause |
| stream_transform | 2.1.2 | BSD-3-Clause |
| string_scanner | 1.4.1 | BSD-3-Clause |
| sync_http | 0.3.1 | BSD-3-Clause |
| synchronized | 3.6.1+1 | MIT |
| term_glyph | 1.2.2 | BSD-3-Clause |
| test_api | 0.7.12 | BSD-3-Clause |
| typed_data | 1.4.0 | BSD-3-Clause |
| uri | 1.0.0 | BSD-3-Clause |
| url_launcher_linux | 3.2.3 | BSD-3-Clause |
| url_launcher_platform_interface | 2.3.2 | BSD-3-Clause |
| url_launcher_web | 2.4.3 | BSD-3-Clause |
| url_launcher_windows | 3.1.6 | BSD-3-Clause |
| uuid | 4.6.0 | MIT |
| vector_math | 2.4.4 | BSD-3-Clause |
| vm_service | 15.4.0 | BSD-3-Clause |
| watcher | 1.2.1 | BSD-3-Clause |
| web | 1.1.2 | BSD-3-Clause |
| web_socket | 1.0.1 | BSD-3-Clause |
| web_socket_channel | 3.0.3 | BSD-3-Clause |
| webdriver | 3.2.0 | Apache-2.0 |
| win32 | 6.4.0 | BSD-3-Clause |
| windows_file_picker | 2.0.2 | MIT |
| xdg_directories | 1.1.0 | BSD-3-Clause |
| xml | 7.1.0 | MIT |
| yaml | 3.1.4 | MIT |
| yaml_edit | 2.2.4 | BSD-3-Clause |

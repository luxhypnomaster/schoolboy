# Версии транспорта и сборки

| Компонент | Зафиксированная версия |
| --- | --- |
| Android upstream | `futpib/iroh-ssh-android@0b918988b2cc3274477c717972f0db421a570078` |
| Клиентский Rust-транспорт | `futpib/iroh-ssh@f7e04ea411b198a334d118675de5e015ae527dae`, пакет 0.2.12 |
| Клиентский Iroh | `iroh 1.3.0`, `rust/Cargo.lock` |
| SSH-клиент | `dartssh2 4.1.0`, `pubspec.lock` |
| Терминал | `futpib/xterm.dart@d96d89f0a8996d22464b541351ff4773b1fa827e`, `pubspec.lock` |
| QR | `flutter_zxing 3.1.0`, `mobile_scanner 7.4.2`, `pubspec.lock` |
| Linux-сервер | `rustonbsd/iroh-ssh` 0.2.12, тег переводится в `c799cfd1f9ef7ba2b199c46f311206415b681f38` |
| Серверный Iroh | `0.94.0`, Cargo.lock серверного тега |
| Linux asset | `iroh-ssh.linux`, SHA-256 `6e39a6b22f14d683598600350ca642d3b67fd0b0a2f2a7b29928ad6cdf032826` |
| Android | arm64-v8a, minSdk 24, compileSdk 36, targetSdk 36 |
| Инструменты сборки | Flutter 3.47.5, JDK 25, Rust 1.100.1, Gradle 9.1.0, AGP 9.0.1, Kotlin 2.3.20, Build Tools 36.0.0, NDK 28.2.13676358 |

Обе реализации согласуют ALPN `/iroh/ssh` и пересылают SSH через двунаправленный поток QUIC. Iroh 1.3.0 использует конфигурацию N0 для поиска Endpoint. Проверка исходников подтверждает форму протокола, фактическое соединение фиксируется отдельно в [протоколе](acceptance.md).

У Linux-бинарника подтверждены вывод `iroh-ssh version 0.2.12` и параметры `server --persist --key-dir … --ssh-port …`. Пакет Android использует исходные файлы блокировки Flutter и Rust. Полный исходный утверждённый PNG сохранён в `assets/branding/scroll-icon.png`. Его SHA-256 — `ccb46d756d98d6977ae239512725a22f57c00957983003bad7e2b7eeeb334c33`.

[Commit клиента](https://github.com/futpib/iroh-ssh-android/tree/0b918988b2cc3274477c717972f0db421a570078) · [Релиз Linux 0.2.12](https://github.com/rustonbsd/iroh-ssh/releases/tag/0.2.12) · [Точный Linux asset](https://github.com/rustonbsd/iroh-ssh/releases/download/0.2.12/iroh-ssh.linux)

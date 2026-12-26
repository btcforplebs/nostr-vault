# NV Android media run: before-datasaver

{"label":"before-datasaver","dataSaver":true,"net":"wifi","serial":"emulator-5580","at":"2026-12-12T14:06:44.621Z","app":"versionCode=158 minSdk=26 targetSdk=36 versionName=3.3.4","avd":"15 / Physical size: 1080x2400"}

| scenario | phase | window s | media MB | photo MB | avatar MB | video MB | other MB | first media byte ms | last media byte ms |
|---|---|---|---|---|---|---|---|---|---|
| feed | launch | 42 | 5.21 | 1.42 | 0.02 | 3.77 | 0.07 | 8954 | 12201 |
| feed | scroll | 53 | 8.44 | 5.74 | 0.00 | 2.69 | 0.02 | 430 | 7465 |
| profile | launch | 41 | 7.93 | 1.32 | 0.02 | 6.60 | 0.07 | 7548 | 20884 |
| profile | open | 43 | 1.16 | 1.16 | 0.00 | 0.00 | 0.15 | 707 | 1234 |
| profile | scroll | 33 | 0.09 | 0.09 | 0.00 | 0.00 | 0.00 | 337 | 8206 |
| media | launch | 53 | 9.13 | 5.41 | 0.33 | 3.39 | 0.14 | 14963 | 18174 |
| media | open | 42 | 6.16 | 0.39 | 0.00 | 5.77 | 0.02 | 184 | 40647 |
| media | scroll | 57 | 16.06 | 2.87 | 0.00 | 13.19 | 0.00 | 21925 | 46074 |
| group | launch | 61 | 7.62 | 1.05 | 0.58 | 5.99 | 0.06 | 32157 | 56887 |
| group | open | 27 | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 | 8284 | 13492 |
| group | scroll | 25 | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 | - | - |

App hiccups during the run (taps may have missed): feed:relaunch, media:relaunch, group:relaunch, group:relaunch, group:relaunch, group:relaunch

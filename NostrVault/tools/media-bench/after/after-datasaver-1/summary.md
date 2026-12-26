# NV Android media run: after-datasaver

{"label":"after-datasaver","dataSaver":true,"net":"wifi","serial":"emulator-5580","at":"2026-12-12T15:26:02.942Z","app":"versionCode=158 minSdk=26 targetSdk=36 versionName=3.3.4","avd":"15 / Physical size: 1080x2400"}

| scenario | phase | window s | media MB | photo MB | avatar MB | video MB | other MB | first media byte ms | last media byte ms |
|---|---|---|---|---|---|---|---|---|---|
| feed | launch | 43 | 1.23 | 1.21 | 0.02 | 0.00 | 0.07 | 7019 | 17697 |
| feed | scroll | 34 | 4.58 | 4.58 | 0.00 | 0.00 | 0.00 | 2416 | 20422 |
| profile | launch | 43 | 1.89 | 1.26 | 0.33 | 0.30 | 0.07 | 8233 | 16414 |
| profile | open | 17 | 0.00 | 0.00 | 0.00 | 0.00 | 0.14 | 1276 | 10800 |
| profile | scroll | 21 | 0.03 | 0.03 | 0.00 | 0.00 | 0.00 | 8985 | 9115 |
| media | launch | 44 | 1.29 | 0.65 | 0.64 | 0.00 | 0.14 | 4464 | 43086 |
| media | open | 17 | 0.80 | 0.80 | 0.00 | 0.00 | 0.07 | 247 | 1414 |
| media | scroll | 18 | 3.17 | 3.17 | 0.00 | 0.00 | 0.00 | 541 | 1299 |
| group | launch | 51 | 0.67 | 0.65 | 0.02 | 0.00 | 0.07 | 8382 | 9461 |
| group | open | 27 | 0.26 | 0.26 | 0.00 | 0.00 | 0.00 | 1519 | 2023 |
| group | scroll | 25 | 0.21 | 0.21 | 0.00 | 0.00 | 0.00 | 2755 | 3058 |

App hiccups during the run (taps may have missed): media:relaunch, group:relaunch

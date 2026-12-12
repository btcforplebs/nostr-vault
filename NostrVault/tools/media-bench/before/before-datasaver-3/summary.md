# NV Android media run: before-datasaver

{"label":"before-datasaver","dataSaver":true,"net":"wifi","serial":"emulator-5580","at":"2026-12-12T14:23:29.833Z","app":"versionCode=158 minSdk=26 targetSdk=36 versionName=3.3.4","avd":"15 / Physical size: 1080x2400"}

| scenario | phase | window s | media MB | photo MB | avatar MB | video MB | other MB | first media byte ms | last media byte ms |
|---|---|---|---|---|---|---|---|---|---|
| feed | launch | 41 | 5.96 | 2.04 | 0.02 | 3.91 | 0.07 | 4225 | 14404 |
| feed | scroll | 37 | 11.73 | 5.11 | 0.00 | 6.62 | 0.00 | 445 | 1808 |
| profile | launch | 44 | 10.01 | 4.41 | 0.64 | 4.95 | 0.08 | 6047 | 25261 |
| profile | open | 17 | 3.99 | 3.99 | 0.00 | 0.00 | 0.12 | 2204 | 2127 |
| profile | scroll | 21 | 0.00 | 0.00 | 0.00 | 0.00 | 0.02 | - | - |
| media | launch | 46 | 10.28 | 5.42 | 0.63 | 4.23 | 0.15 | 28301 | 44675 |
| media | open | 33 | 4.43 | 0.77 | 0.00 | 3.66 | 0.07 | 243 | 1857 |
| media | scroll | 17 | 6.71 | 3.15 | 0.00 | 3.56 | 0.00 | 914 | 5467 |
| group | launch | 45 | 4.92 | 1.39 | 0.01 | 3.52 | 0.07 | 5885 | 10311 |
| group | open | 26 | 3.44 | 0.31 | 0.00 | 3.13 | 0.00 | 912 | 3002 |
| group | scroll | 47 | 1.25 | 0.17 | 0.00 | 1.08 | 0.00 | 4527 | 9266 |

App hiccups during the run (taps may have missed): profile:relaunch, media:relaunch, media:anr

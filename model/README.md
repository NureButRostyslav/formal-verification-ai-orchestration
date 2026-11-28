# Модель оркестрації AI-агентів для SPIN

| Файл | Зміст |
|---|---|
| `common.pml` | оголошення, модель середовища (Planner, Researcher, Validator, Tool, Clock), інструментування властивостей (S1–S3) і LTL-формули (S4, C1, L1, R1, R2, X1) |
| `orchestrator_v1.pml` | «наївна» логіка оркестратора |
| `orchestrator_v2.pml` | виправлена логіка (F1–F5) |
| `run_checks.sh` | усі перевірки для v1 і v2 → `results/summary.tsv`, траси контрприкладів `results/*_msc.txt` |
| `e1_random_sim.sh` | експеримент E1: випадкова симуляція проти вичерпної перевірки |
| `e2_scaling.sh` | експеримент E2: ріст простору станів v2 залежно від K і бюджету |
| `results/` | сирі журнали pan, траси (`.trail`), відтворення (`_replay.txt`), діаграми повідомлень (`_msc.txt`) |

Інструменти: SPIN 6.5.3, зібраний з офіційних сирців (https://github.com/nimble-code/Spin); компілятор C – MinGW gcc 13.1. Підійде будь-який gcc.

## Запуск (Git Bash)

Скрипти беруть `spin` і `gcc` із `PATH`. Якщо їх там немає, задайте шляхи змінними:

```bash
export SPIN=/c/tools/spin/spin.exe       # абсолютний шлях до SPIN
export MINGW_BIN=/c/mingw64/bin          # тека з gcc
```

```bash
bash run_checks.sh          # ~2 хв
bash e1_random_sim.sh 500   # ~10 хв
bash e2_scaling.sh          # ~7 хв (K=3, B=2 упирається в ліміт 6 ГБ)
```

## Ручна перевірка однієї властивості

```bash
SPIN=${SPIN:-spin}
$SPIN -a -DCHECK_S1 orchestrator_v1.pml          # згенерувати верифікатор pan.c
gcc -O2 -w -DSAFETY -DNOCLAIM -o pan.exe pan.c    # скомпілювати
./pan.exe -E                                       # перевірити асерти (без кінцевих станів)
$SPIN -t -c -DCHECK_S1 orchestrator_v1.pml         # контрприклад як діаграма повідомлень
```

LTL: `gcc -O2 -w -o pan.exe pan.c && ./pan.exe -a -f -N L1` (вибір формули через `-N`).
Livelock: `gcc -O2 -w -DNP -DNOCLAIM -DNFAIR=3 -o pan.exe pan.c && ./pan.exe -l -f`.
Для v1 перевірки живості потребують `-DNOREDUCE` (слабка справедливість несумісна з частковою редукцією порядку за наявності рандеву-каналів).

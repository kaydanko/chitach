#!/usr/bin/env python3
"""Наголоси з корпусу Open TTS Ukrainian → третє джерело словника.

    Scripts/mine-stress-corpus.py [--out-dir Scripts] [--cache ШЛЯХ]

Корпус (`speech-uk/opentts-lada`, `-mykyta`, `-tetiana` на Hugging Face,
Apache 2.0) несе колонку `transcription_stressed`: той самий текст із наголосом
через U+0301. Це та сама розмітка, якою навчали модель Piper, тож і конвенція
та сама.

Пишемо `Scripts/uk-stress-corpus.txt` — форми, яких основне джерело не знає.

Омографів серед них немає, і вирішуємо це не ми. `uk_homographs.txt` злитого
проєкту перелічує 63 890 форм, наголос яких змінюється за формою (ру́ки — мн.,
руки́ — род. одн.), за значенням (за́мок/замо́к) або вільно (за́вжди/завжди́).
Саме через цей список злитий словник не містить ні `коли`, ні `ноги`, ні
`помилка`, і ми його шануємо: взяти такі форми з корпусу означало б повернути
те, що там відкинули свідомо. Словник, який вимовляє слово хибно з повною
впевненістю, гірший за словник, який мовчить.

Корпус і сам доводить двозначність — там, де дав формі два різні наголоси,
кожен бачений хоча б двічі (`ноги` — 51 раз но́ги проти 2 ноги́). Таких 57,
33 з них у списку, а решту 24 додаємо від себе: спостереження важить не менше
за список.

Колонкою «омограф» із `uk_stress_repo.txt` не користуємося: вона позначає збіг
форм між лемами, а не розбіжність наголосу, тож під нею `вона`, `буде`,
`брата`. Корпус підтвердив її лише для 27 із 217 позначених форм, які бачив.

Запускається вручну. Застосунок у мережу не ходить — на екрані підтримки
написано «без збору даних»; у мережу ходить цей скрипт на машині розробника,
як `export-stress-dictionary.py` ходить у сусідній репозиторій.
"""
import argparse
import collections
import json
import pathlib
import re
import sys
import threading
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor

VOICES = {"lada": 6962, "mykyta": 6436, "tetiana": 5227}
STEP = 100
WORKERS = 3  # вісім ловить 429
ACUTE = "́"
VOWELS = set("аеиіоуяюєї")
ALLOWED = set("абвгдежзийклмнопрстуфхцчшщьюяєіїґ'-")
WORD = re.compile(r"(?:[^\W\d_]|́)+(?:[-'’](?:[^\W\d_]|́)+)*", re.U)


def fetch(cache: pathlib.Path) -> list[tuple[str, str]]:
    """Тягне речення, по сотні за раз, із продовженням після обриву."""
    done: dict[tuple[str, int], list] = {}
    if cache.exists():
        for line in cache.open(encoding="utf-8"):
            item = json.loads(line)
            done[tuple(item["k"])] = item["rows"]

    jobs = [(v, o) for v, n in VOICES.items() for o in range(0, n, STEP)
            if (v, o) not in done]
    if jobs:
        print(f"тягнемо {len(jobs)} блоків по {STEP} речень")
        lock = threading.Lock()
        handle = cache.open("a", encoding="utf-8")

        def one(job):
            voice, off = job
            url = (f"https://datasets-server.huggingface.co/rows"
                   f"?dataset=speech-uk%2Fopentts-{voice}"
                   f"&config=default&split=train&offset={off}&length={STEP}")
            for attempt in range(5):
                try:
                    with urllib.request.urlopen(url, timeout=120) as response:
                        payload = json.load(response)
                    break
                except Exception as error:  # noqa: BLE001 — хочемо будь-яку
                    if attempt == 4:
                        print(f"  {voice} {off}: кинули, {error}")
                        return
                    time.sleep(4 * (attempt + 1))
            rows = [[r["row"].get("transcription"), r["row"].get("transcription_stressed")]
                    for r in payload.get("rows", [])]
            rows = [r for r in rows if r[0] and r[1]]
            with lock:
                handle.write(json.dumps({"k": [voice, off], "rows": rows},
                                        ensure_ascii=False) + "\n")
                handle.flush()
                done[job] = rows

        with ThreadPoolExecutor(max_workers=WORKERS) as pool:
            list(pool.map(one, jobs))
        handle.close()

    rows = [tuple(r) for block in done.values() for r in block]
    print(f"речень: {len(rows)}")
    return rows


def observations(rows) -> dict[str, collections.Counter]:
    """Форма → які наголоси корпус їй давав і скільки разів."""
    seen: dict[str, collections.Counter] = collections.defaultdict(collections.Counter)
    bad_mark = bad_multi = 0
    for _, marked in rows:
        for match in WORD.finditer(marked):
            positions, plain = [], []
            for ch in match.group(0):
                if ch == ACUTE:
                    positions.append(len(plain))
                else:
                    plain.append(ch)
            form = "".join(plain).lower()
            if not positions or sum(c in VOWELS for c in form) < 2:
                continue
            if not set(form) <= ALLOWED:
                continue
            if any(not 1 <= p <= len(form) or form[p - 1] not in VOWELS
                   for p in positions):
                bad_mark += 1
                continue
            if len(positions) > 1 and "-" not in form:
                bad_multi += 1
                continue
            seen[form][tuple(positions)] += 1
    print(f"  відкинуто токенів: акут не на голосній {bad_mark}, "
          f"кілька акутів без дефіса {bad_multi}")
    return seen


def homographs(path: pathlib.Path) -> set[str]:
    """`uk_homographs.txt` → імена форм, наголос яких вирішує речення.

    Цей список веде сам злитий проєкт, і злитий словник саме через нього не
    містить ні `ноги`, ні `коли`, ні `помилка`. Ми його тільки шануємо: з
    корпусу такі форми не беремо, щоб не повернути те, що там відкинули
    свідомо."""
    out = set()
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("#") or " = " not in line:
            continue
        form = line.partition(" = ")[0].strip()
        if form and " " not in form:
            out.add(form.lower())
    return out


def flagged_homographs(path: pathlib.Path) -> set[str]:
    """Колонка «омограф» у `uk_stress_repo.txt` — лише для порівняння.

    Вона позначає збіг форм між лемами, а не розбіжність наголосу, тож під нею
    опиняються `вона`, `буде`, `брата`. Нею не користуємося; друкуємо, щоб
    видно було, наскільки вона розходиться зі справжнім списком."""
    out = set()
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("#"):
            continue
        columns = line.split("\t")
        if len(columns) >= 5 and columns[4].strip():
            out.add(columns[0].strip().lower())
    return out


def reading(form: str, positions: tuple[int, ...]) -> str:
    out = form
    for position in sorted(positions, reverse=True):
        out = out[:position - 1] + "+" + out[position - 1:]
    return out


def main() -> None:
    root = pathlib.Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser()
    parser.add_argument("--out-dir", type=pathlib.Path, default=root / "Scripts")
    parser.add_argument(
        "--repo",
        type=pathlib.Path,
        default=pathlib.Path.home() / "proj/myVoiceGenerator/data/uk_stress_repo.txt",
    )
    parser.add_argument(
        "--source",
        type=pathlib.Path,
        default=pathlib.Path.home() / "proj/myVoiceGenerator/data/uk_stress_dict.txt",
        help="основне джерело: з нього беремо, яких форм бракує",
    )
    parser.add_argument(
        "--homographs",
        type=pathlib.Path,
        default=pathlib.Path.home() / "proj/myVoiceGenerator/data/uk_homographs.txt",
        help="форми, наголос яких вирішує речення; з корпусу їх не беремо",
    )
    parser.add_argument("--cache", type=pathlib.Path,
                        default=root / "build/opentts-rows.jsonl")
    args = parser.parse_args()

    args.cache.parent.mkdir(parents=True, exist_ok=True)
    seen = observations(fetch(args.cache))
    print(f"форм із наголосом: {len(seen)}")

    listed = homographs(args.homographs)
    proven = {form for form, counts in seen.items()
              if sum(1 for n in counts.values() if n >= 2) >= 2}
    ambiguous = listed | proven
    flagged = flagged_homographs(args.repo)
    print(f"  омографів у списку злитого проєкту: {len(listed)}")
    print(f"    корпус сам довів двозначність {len(proven)} формам, "
          f"з них у списку {len(proven & listed)}, "
          f"решту {len(proven - listed)} додаємо від себе")
    print(f"    (колонка «омограф» у MIT-джерелі позначає {len(flagged)}, "
          f"а корпус підтвердив {len(flagged & proven)} — нею не користуємося)")

    known = set()
    for line in args.source.read_text(encoding="utf-8").splitlines():
        if line.startswith("#"):
            continue
        form = line.replace("+", "")
        if " " not in form:
            known.add(form.lower())

    # Поріг у два спостереження. Одиничні випадки — це переважно склейки на
    # кшталт `алеколи` чи `аджеж`: у транскрипціях інколи бракує пробілу, і
    # «але коли» приходить одним токеном. Двічі одна й та сама склейка не
    # повторюється, а справжнє слово повторюється.
    fresh = {}
    once = 0
    for form, counts in seen.items():
        if form in known or form in ambiguous:
            continue
        positions, count = counts.most_common(1)[0]
        if count < 2:
            once += 1
            continue
        fresh[form] = positions
    print(f"  нових форм для словника: {len(fresh)} "
          f"(ще {once} бачено по разу — не беремо)")

    corpus_path = args.out_dir / "uk-stress-corpus.txt"
    corpus_path.write_text(
        "# Наголоси з корпусу Open TTS Ukrainian, яких основне джерело не знає.\n"
        "#\n"
        "# Зроблено `Scripts/mine-stress-corpus.py`, не редагуйте вручну.\n"
        "# Джерело: speech-uk/opentts-{lada,mykyta,tetiana} на Hugging Face,\n"
        "# колонка `transcription_stressed`. Ліцензія Apache 2.0, упорядник\n"
        "# Yehor Smoliakov, депозит Zenodo 7396774. Див. THIRD_PARTY_LICENSES.md.\n"
        "#\n"
        "# Формат як в основному джерелі: `+` перед наголошеною голосною.\n"
        "# Кожну форму корпус показав хоча б двічі з цим наголосом.\n"
        "# Омографів тут немає: їх перелічує `uk_homographs.txt` злитого\n"
        "# проєкту, і ми його шануємо.\n"
        + "".join(f"{reading(form, positions)}\n"
                  for form, positions in sorted(fresh.items())),
        encoding="utf-8",
    )
    print(f"Записано: {corpus_path} ({len(fresh)} форм)")



if __name__ == "__main__":
    main()

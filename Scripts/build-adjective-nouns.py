#!/usr/bin/env python3
"""Омографи «прикметник ⟷ іменник» → ресурс застосунку.

    Scripts/build-adjective-nouns.py [--ambiguous ШЛЯХ] [--out ШЛЯХ]

Другий за величиною клас українських омографів після відмінкового. Те саме
написання — то прикметник, то іменник, і наголос у них різний:

    сиру   = с+иру {NOUN Sing Gen Masc}  |  сир+у {ADJ Sing Acc Fem}
    дорогу = дор+огу {NOUN Sing Acc Fem} |  дорог+у {ADJ Sing Acc Fem}
    святу  = св+яту {NOUN Sing Acc Fem}  |  свят+у {ADJ Sing Acc Fem}

Словник тут сам не вирішить: «кусок с+иру» і «сир+у землю» пишуться однаково.

Вирішує **наступне слово**, і цього досить. Прикметник в українській стоїть
перед своїм іменником і узгоджується з ним, а закінчення самого прикметника
каже рід, число й відмінок — отже й те, чим може закінчуватись іменник поруч.
Якщо наступне слово так і закінчується, читаємо прикметникове прочитання;
якщо ні (там прийменник, прислівник, кома або кінець речення) — іменникове.

Зміряно на еталоні lang-uk (1 026 речень, `Scripts/eval-stress-benchmark.py`),
на 59 випадках цього класу:

| | правильно | хибно | мовчимо |
|---|---|---|---|
| було (словник) | 24 | 11 | 24 |
| з правилом згоди | 50 | 9 | 0 |

На всьому еталоні: слова 86,0 → 86,3%, речення без помилок 29,1 → 30,3%,
двозначні 44,1 → 46,5%, хибний склад не виріс (2,1%).

Файл — список обох прочитань: форма, наголос прикметника, наголос іменника.
Саме правило живе в застосунку (`AdjectiveAgreement.swift`), бо воно дивиться
на сусіднє слово, а файл про сусідів не знає.

Беремо лише ті форми, де одне прочитання має тег `ADJ` і не має `NOUN`, друге
— навпаки, і наголоси в них різні. Прізвища й топоніми (`PROPN`) не беремо:
правило про згоду до них не стосується.

Запускається вручну, разом із `export-stress-dictionary.py`.
"""
import argparse
import pathlib
import re
import sys

READING = re.compile(r"^(\S+)\s*(?:\{(.*)\})?$")
VOWELS = set("аеиіоуяюєї")
ALLOWED = set("абвгдежзийклмнопрстуфхцчшщьюяєіїґ'")


def positions_of(marked: str) -> tuple[int, ...]:
    """«сир+у» → (4,): номер наголошеної голосної, рахуючи з одиниці."""
    positions, letters = [], 0
    for character in marked:
        if character == "+":
            positions.append(letters + 1)
        else:
            letters += 1
    return tuple(positions)


def readings(line: str):
    """Рядок списку омографів → форма й усі її прочитання з тегами."""
    form, _, rest = line.partition("=")
    parsed = []
    for part in rest.split("|"):
        match = READING.match(part.strip())
        if not match:
            return None, None
        groups = [
            group.strip() for group in (match.group(2) or "").split(";") if group.strip()
        ]
        parsed.append((match.group(1), groups))
    return form.strip(), parsed


def parts_of_speech(groups) -> set[str]:
    """Перші слова тегів: `NOUN Sing Gen Masc` → `NOUN`."""
    found = set()
    for group in groups:
        words = group.split()
        if words:
            found.add(words[0])
    return found


def adjective_noun(parsed) -> tuple[int, int] | None:
    """(наголос прикметника, наголос іменника) або `None`, якщо клас не той."""
    adjective = noun = None
    for marked, groups in parsed:
        positions = positions_of(marked)
        if len(positions) != 1:
            continue
        poses = parts_of_speech(groups)
        if poses == {"ADJ"} and adjective is None:
            adjective = positions[0]
        if poses == {"NOUN"} and noun is None:
            noun = positions[0]
    if adjective and noun and adjective != noun:
        return adjective, noun
    return None


def main() -> None:
    root = pathlib.Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--ambiguous",
        type=pathlib.Path,
        default=pathlib.Path.home() / "proj/myVoiceGenerator/data/uk_homographs.txt",
        help="список омографів злитого проєкту",
    )
    parser.add_argument(
        "--out",
        type=pathlib.Path,
        default=root / "Sources/Resources/uk-adjective-nouns.txt",
    )
    args = parser.parse_args()
    if not args.ambiguous.exists():
        sys.exit(f"Немає джерела: {args.ambiguous}")

    rows: dict[str, tuple[int, int]] = {}
    for line in args.ambiguous.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        form, parsed = readings(line)
        if not parsed or len(parsed) < 2:
            continue
        form = form.lower()
        if " " in form or not set(form) <= ALLOWED:
            continue
        split = adjective_noun(parsed)
        if not split:
            continue
        adjective, noun = split
        if max(adjective, noun) > len(form):
            continue
        if form[adjective - 1] not in VOWELS or form[noun - 1] not in VOWELS:
            continue
        rows[form] = split

    lines = [
        "# Омографи, де те саме написання — то прикметник, то іменник:",
        "# «сир+у землю» проти «кусок с+иру», «дорог+у ціну» проти «дор+огу».",
        "#",
        "# Зроблено `Scripts/build-adjective-nouns.py`, не редагуйте вручну.",
        "# Джерело: `uk_homographs.txt` злитого проєкту (ULIF через",
        "# ukrainian-word-stress, MIT).",
        "#",
        "# Формат: форма, наголос прикметника, наголос іменника. Числа —",
        "# номери самих наголошених голосних, рахуючи символи з одиниці, та",
        "# сама конвенція, що в `uk-stress.bin`.",
        "#",
        "# Котре з двох читати, вирішує наступне слово: прикметник стоїть",
        "# перед своїм іменником і узгоджується з ним. Правило — у",
        "# `AdjectiveAgreement.swift`.",
    ]
    for form, (adjective, noun) in sorted(rows.items()):
        lines.append(f"{form}\t{adjective}\t{noun}")
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"Записано: {args.out} ({len(rows)} форм)")


if __name__ == "__main__":
    main()

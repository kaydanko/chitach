#!/usr/bin/env python3
"""Омографи «родовий однини ⟷ називний множини» → ресурс застосунку.

    Scripts/build-homograph-cases.py [--ambiguous ШЛЯХ] [--out ШЛЯХ]

Найчастіший клас українських омографів — це той, де наголос розрізняє відмінок
одного й того самого слова: `земл+і` (родовий однини) проти `з+емлі`
(називний множини). Так само `слова́`/`сло́ва`, `води́`/`во́ди`, `села́`/`се́ла`,
`моря́`/`мо́ря`, `річки́`/`рі́чки`. Словник тут сам не вирішить — ні наш, ні
чужий, бо вирішує речення.

Але речення вирішує не завжди складно. Зміряно на еталоні lang-uk, що в цьому
класі наголос називає **сусіднє слово**, і називає точно:

| підказка | випадків | правильно |
|---|---|---|
| попереднє слово — означення на `-ого`/`-ої` | 41 | 100% |
| попереднє слово — прийменник родового | 21 | 95% |
| попереднє слово — присудок у множині | 11 | 100% |
| попереднє слово — означення на `-их`/`-ими` | 1 | 100% |

Решту випадків цього класу віддаємо словникові, як і досі: підказка, яка не
спрацювала, нічого не псує.

Файл — список обох прочитань: форма, наголос родового однини, наголос
називного множини. Правило вибору живе в застосунку (`HomographCases.swift`),
бо воно дивиться на сусіднє слово, а файл про сусідів не знає.

Беремо лише ті форми зі списку омографів, де одне прочитання має тег
`Sing Gen` і не має множини, а друге — навпаки. Решта класів («перед» як
прийменник і як іменник, «назви» як наказ і як іменник) тут не живе: їх
вирішують інші підказки, і їх ще не зміряно.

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
    """«земл+і» → (5,): номер наголошеної голосної, рахуючи з одиниці."""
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
        tags = " ".join(
            tag.strip() for tag in (match.group(2) or "").split(";") if tag.strip()
        )
        parsed.append((match.group(1), tags))
    return form.strip(), parsed


def case_split(parsed) -> tuple[int, int] | None:
    """(родовий однини, називний множини) або `None`, якщо клас не той."""
    genitive = plural = None
    for marked, tags in parsed:
        positions = positions_of(marked)
        if len(positions) != 1:
            continue
        is_genitive = "Sing Gen" in tags
        is_plural = "Plur Nom" in tags or "Plur Acc" in tags
        if is_genitive and not is_plural and genitive is None:
            genitive = positions[0]
        if is_plural and not is_genitive and plural is None:
            plural = positions[0]
    if genitive and plural and genitive != plural:
        return genitive, plural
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
        default=root / "Sources/Resources/uk-homograph-cases.txt",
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
        split = case_split(parsed)
        if not split:
            continue
        genitive, plural = split
        if max(genitive, plural) > len(form):
            continue
        if form[genitive - 1] not in VOWELS or form[plural - 1] not in VOWELS:
            continue
        rows[form] = split

    lines = [
        "# Омографи, де наголос розрізняє відмінок: родовий однини ⟷ називний",
        "# множини. «земл+і» проти «з+емлі», «слов+а» проти «сл+ова».",
        "#",
        "# Зроблено `Scripts/build-homograph-cases.py`, не редагуйте вручну.",
        "# Джерело: `uk_homographs.txt` злитого проєкту (ULIF через",
        "# ukrainian-word-stress, MIT).",
        "#",
        "# Формат: форма, наголос родового однини, наголос називного множини.",
        "# Числа — номери самих наголошених голосних, рахуючи символи з одиниці,",
        "# та сама конвенція, що в `uk-stress.bin`.",
        "#",
        "# Котре з двох читати, вирішує сусіднє слово; правило — у",
        "# `HomographCases.swift`. Де підказки немає, слово читає словник.",
    ]
    for form, (genitive, plural) in sorted(rows.items()):
        lines.append(f"{form}\t{genitive}\t{plural}")
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"Записано: {args.out} ({len(rows)} форм)")


if __name__ == "__main__":
    main()

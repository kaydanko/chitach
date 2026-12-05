#!/usr/bin/env python3
"""Відсіває зі злитого словника все, що туди привів Вікісловник.

`myVoiceGenerator/data/uk_stress_dict.txt` зліплений із чотирьох джерел, і
провенансу в самому файлі немає: рядок `вод+а` не каже, хто поставив плюс.
Три джерела дозвільні — ULIF через `ukrainian-word-stress`, свій
`uk_stress_repo.txt` і свій `lexicon.txt`, — а четверте, Вікісловник
(`uk_stress_extra.txt` і `uk_stress_fixes.txt`), під CC BY-SA 4.0, тобто
копілефт, який тягне за собою і тертя з FairPlay у App Store. Відпускаємо його.

Відсівати за назвою файлу не можна: 1 879 форм із `uk_stress_extra.txt` ULIF
знає теж, і за назвою вони згоріли б за компанію. Тому питаємо джерела напряму
й лишаємо рядок, лише якщо саму позицію підтверджує дозвільне:

* ULIF знає форму, і позиція серед його варіантів;
* або `uk_stress_repo.txt` дає цю форму з цією позицією;
* або `lexicon.txt` дає цю форму з цією позицією.

Решту викидаємо цілою формою, а не відкочуємо до ULIF: 980 рядків
`uk_stress_fixes.txt` — це саме місця, де ULIF помиляється (`би́лись`, а він
каже `били́сь`), і повернути туди його позицію означало б везти певну помилку.
Форми, якої немає, голос угадує сам; форму з хибним наголосом він вимовляє
хибно і впевнено.

Запускати інтерпретатором myVoiceGenerator — трія ULIF лежить у його залежностях:

    ~/proj/myVoiceGenerator/.venv/bin/python Scripts/permissive-stress-dict.py
"""
import argparse
import pathlib
import sys


def positions_of(marked: str) -> tuple[int, ...]:
    """`вод+а` → (4,): 1-based індекс самої наголошеної голосної."""
    out, shift = [], 0
    for i, char in enumerate(marked):
        if char == "+":
            out.append(i - shift + 1)
            shift += 1
    return tuple(out)


def read_lexicon(path: pathlib.Path) -> dict[str, set[tuple[int, ...]]]:
    """`термін = як читати`, одне слово на бік, → {форма: {позиції}}.

    Багатослівні читання (`id = ай д+і`) нас не обходять: у словник ідуть
    окремі словоформи."""
    out: dict[str, set[tuple[int, ...]]] = {}
    if not path.exists():
        return out
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line.strip() or line.startswith("#") or " = " not in line:
            continue
        term, _, reading = line.partition(" = ")
        reading = reading.strip()
        if " " in reading or " " in term.strip():
            continue
        out.setdefault(reading.replace("+", ""), set()).add(positions_of(reading))
    return out


def read_repo(path: pathlib.Path) -> dict[str, set[tuple[int, ...]]]:
    """`форма<TAB>читання<TAB>джерело<TAB>частина мови[<TAB>прапорці]`."""
    out: dict[str, set[tuple[int, ...]]] = {}
    if not path.exists():
        return out
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        out.setdefault(parts[0], set()).add(positions_of(parts[1]))
    return out


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    source = pathlib.Path.home() / "proj/myVoiceGenerator"
    parser.add_argument("--source", type=pathlib.Path, default=source,
                        help="корінь myVoiceGenerator")
    parser.add_argument("--out", type=pathlib.Path,
                        default=pathlib.Path(__file__).resolve().parent.parent
                        / "build/uk-stress-permissive.txt",
                        help="куди писати відсіяний словник (продукт збірки)")
    args = parser.parse_args()

    try:
        from ukrainian_word_stress.stressify_ import (_load_dictionary,
                                                      _parse_dictionary_value)
    except ImportError:
        sys.exit("Потрібен інтерпретатор myVoiceGenerator: "
                 "~/proj/myVoiceGenerator/.venv/bin/python")

    trie = _load_dictionary()
    repo = read_repo(args.source / "data/uk_stress_repo.txt")
    lexicon = read_lexicon(args.source / "lexicon.txt")
    print(f"дозвільні джерела: ULIF {len(trie)}, "
          f"uk_stress_repo.txt {len(repo)}, lexicon.txt {len(lexicon)}")

    def ulif(form: str) -> set[tuple[int, ...]]:
        try:
            raw = trie[form]
        except KeyError:
            return set()
        return {tuple(sorted(stress)) for value in raw
                for _tags, stress in _parse_dictionary_value(value)}

    kept: list[str] = []
    by_source = {"ULIF": 0, "repo": 0, "lexicon": 0}
    dropped = 0
    merged = args.source / "data/uk_stress_dict.txt"
    for line in merged.read_text(encoding="utf-8").splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        form, positions = line.replace("+", ""), positions_of(line)
        if positions in ulif(form):
            by_source["ULIF"] += 1
        elif positions in repo.get(form, ()):
            by_source["repo"] += 1
        elif positions in lexicon.get(form, ()):
            by_source["lexicon"] += 1
        else:
            dropped += 1
            continue
        kept.append(line)

    print(f"  рядків злитого словника: {len(kept) + dropped}")
    for name, count in by_source.items():
        print(f"    підтверджує {name}: {count}")
    print(f"    не підтверджує ніхто, тобто Вікісловник: {dropped}")
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text("\n".join(kept) + "\n", encoding="utf-8")
    print(f"Записано: {args.out} ({args.out.stat().st_size / 1e6:.1f} МБ)")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Не омографи, а варіанти наголосу → ще одне джерело словника.

    Scripts/settle-stress-variants.py [--ambiguous ШЛЯХ] [--source ШЛЯХ]
                                      [--out ШЛЯХ] [--prefix N] [--witnesses N]

`uk_homographs.txt` злитого проєкту перелічує 60 471 форму, і словник не
везе жодної: наголос у них нібито вирішує речення. Але сам список показує,
що це неправда для більшості. Поряд із кожним прочитанням він пише граматичні
ознаки, і в 73,7% записів ознаки з обох боків **однакові**:

    заздрю = з+аздрю {VERB Sing; NOUN Sing Acc Fem} | з+аздр+ю {VERB Sing}

Це не два різні слова, як за́мок і замо́к. Це одна форма одного дієслова з
двома дозволеними наголосами, літературним і розмовним. Жодне речення їх не
розрізнить, тож мовчання нічого не береже: воно просто віддає вибір моделі,
а та вгадує. «Заздрю планетам» у «Intermezzo» модель прочитала «заздрю́».

Тому вертаємо такі форми — за тим самим правилом двох незалежних ознак, що
й `mine-stress-corpus.py`.

**Ознака перша: список суперечить сам собі.** Теги всіх прочитань однакові,
або теги решти вкладаються в теги першого (тоді перше прочитання покриває
все, що покриває друге, і в будь-якому реченні годиться не гірше).

**Ознака друга: решта парадигми, яку джерело вже несе.** Беремо форми, що
починаються так само, і зараховуємо лише тих свідків, які самі наголошені
всередині спільної частини: наголос «заздра́виці» на шостому складі про
корінь «заздр» не каже нічого. Якщо свідків щонайменше троє і всі до одного
кажуть той самий склад, що й перше прочитання, вагання немає.

Зміряно на еталоні lang-uk (`eval-stress-benchmark.py`, 1 026 речень):

| | було | стало |
|---|---|---|
| точно по словах | 81,1% | 82,2% |
| мовчимо | 18,1% | 16,6% |
| хибний склад | 0,8% | 1,2% |
| точність серед відповідей | 99,0% | 98,6% |

Тобто 1,5 пункту мовчання перетворюються на 1,1 пункту правильних читань і
0,4 пункту хибних. Ціну видно, і вона свідома: доки наголосів не чула Леся,
мовчання було безпечним, а з Piper мовчання означає здогад моделі.

Пороги навмисно консервативні. На префіксі в 3 літери точність по словах
росте до 83,8%, але ламаються частотні слова («ро́ках» замість «рока́х»), а
такі чути в кожному абзаці.

Запускається вручну, перед `export-stress-dictionary.py`.
"""
import argparse
import bisect
import collections
import pathlib
import re
import sys

READING = re.compile(r"^(\S+)\s*(?:\{(.*)\})?$")


def positions_of(marked: str) -> tuple[int, ...]:
    """«з+аздрю» → (2,): номер наголошеної голосної, рахуючи з одиниці.

    Та сама конвенція, що в ULIF, myVoiceGenerator і `uk-stress.bin`. Не
    номер складу: переведення між двома конвенціями — найкоротший шлях
    посадити помилку в кожне слово.
    """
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
        tags = frozenset(t.strip() for t in (match.group(2) or "").split(";") if t.strip())
        parsed.append((match.group(1), tags))
    return form.strip(), parsed


def load_candidates(path: pathlib.Path):
    """Форми, які список омографів сам не вважає двозначними."""
    homographs, candidates = set(), {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        form, parsed = readings(line)
        if not parsed:
            continue
        homographs.add(form.lower())
        if len(parsed) < 2:
            continue
        tags = [t for _, t in parsed]
        same = all(t == tags[0] for t in tags)
        covered = all(t <= tags[0] for t in tags[1:])
        if not (same or covered):
            continue
        marked, _ = parsed[0]
        positions = positions_of(marked)
        # Кілька наголосів буває лише в дефісних сполуках — то кілька слів,
        # і парадигмою їх не перевірити.
        if len(positions) == 1:
            candidates[form.lower()] = positions
    return homographs, candidates


def load_witnesses(path: pathlib.Path, homographs: set[str]) -> dict[str, tuple[int, ...]]:
    """Джерело без омографів: те, що й так їде в словник."""
    witnesses = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if "\t" in line:
            line = line.split("\t")[1].strip()
        form = line.replace("+", "").lower()
        if not form or " " in form or form in homographs:
            continue
        positions = positions_of(line)
        if len(positions) == 1:
            witnesses[form] = positions
    return witnesses


def confirmed_by_paradigm(word, positions, witnesses, keys, min_prefix, min_witnesses):
    stress = positions[0]
    length = max(min_prefix, stress + 1)
    if length >= len(word):
        return False
    prefix = word[:length]
    index = bisect.bisect_left(keys, prefix)
    seen = 0
    while index < len(keys) and keys[index].startswith(prefix):
        other = keys[index]
        index += 1
        if other == word:
            continue
        theirs = witnesses[other]
        # Свідок, наголошений поза спільною частиною, про неї не свідчить.
        if theirs[0] > length:
            continue
        if theirs != positions:
            return False
        seen += 1
        # Довгі гнізда нічого не додають: один незгодний уже вернув би False.
        if seen > 400:
            break
    return seen >= min_witnesses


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
        "--source",
        type=pathlib.Path,
        default=root / "build/uk-stress-permissive.txt",
        help="джерело словника: з нього беремо свідків",
    )
    parser.add_argument(
        "--out", type=pathlib.Path, default=root / "Scripts/uk-stress-variants.txt"
    )
    parser.add_argument("--prefix", type=int, default=5, help="найкоротша спільна частина")
    parser.add_argument("--witnesses", type=int, default=3, help="скільки форм мають згодитися")
    args = parser.parse_args()

    for path in (args.ambiguous, args.source):
        if not path.exists():
            sys.exit(f"Немає джерела: {path}")

    homographs, candidates = load_candidates(args.ambiguous)
    print(f"Список омографів: {len(homographs)} форм з {args.ambiguous.name}")
    print(f"  з них не двозначні за власними тегами: {len(candidates)}")

    witnesses = load_witnesses(args.source, homographs)
    keys = sorted(witnesses)
    print(f"Свідків у джерелі (без омографів): {len(witnesses)}")

    settled = {
        word: positions
        for word, positions in sorted(candidates.items())
        if confirmed_by_paradigm(
            word, positions, witnesses, keys, args.prefix, args.witnesses
        )
    }
    print(f"  підтверджено парадигмою: {len(settled)}")

    lines = [
        "# Вернені варіанти наголосу — не омографи, а дві норми тієї самої форми.",
        "# Зроблено Scripts/settle-stress-variants.py; правити руками немає сенсу.",
        f"# Правило: однакові теги в списку омографів + щонайменше {args.witnesses} форми",
        f"# зі спільним початком у {args.prefix}+ літер, усі з тим самим наголосом.",
    ]
    for word, positions in settled.items():
        stress = positions[0]
        lines.append(word[: stress - 1] + "+" + word[stress - 1 :])
    args.out.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"  записано {args.out}")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Омографи, яким MIT-словник дає один наголос → ще одне джерело словника.

    Scripts/unlock-stress-homographs.py [--ambiguous ШЛЯХ] [--repo ШЛЯХ]
                                        [--corpus ШЛЯХ] [--out ШЛЯХ]

`uk_homographs.txt` злитого проєкту тримає 63 896 форм за двозначні, і словник
не везе жодної. Правило було просте: словник, який вимовляє слово хибно з
повною впевненістю, гірший за словник, який мовчить.

**Зміряно 7 грудня 2026, і правило не витримало.** Мовчання не означає тиші:
воно означає, що наголос ставить модель. Беремо 132 форми, на яких словник
мовчить, а MIT-словник наголос називає, і питаємо, що з ними робить сама
модель Piper. Питаємо не на слух: рендеримо слово без наголосу й з акутом на
кожній голосній, із вимкненим шумом, тож рендер детермінований, і порівнюємо
обвідні енергії. Яка позначена версія схожа на непозначену, та й є наголосом,
який модель поставила від себе. Детектор перевірено перехресно між голосами
на 24 словах із безсумнівним наголосом: 21 правильно.

| на тих самих 132 формах (373 випадки в еталоні) | форм | випадків |
|---|---|---|
| модель, коли ми мовчимо | 46% | 42% |
| MIT-словник | 68% | **78%** |

Тобто мовчання тут не обережність, а гірший із двох здогадів. Тому вертаємо.

**Правило перше.** Форма стоїть у списку омографів; `uk_stress_repo.txt`
(MIT, зібраний з іншого матеріалу) дає їй **рівно один** наголос; корпус Open
TTS, якщо він цю форму бачив, не називає іншого.

Корпус тут вето, а не свідок: він бачив лише 542 з 43 752 замкнених форм, тож
як умову його не поставити, але там, де він бачив і не згоден, форму краще
лишити моделі. Зміряно: вето забирає 60 форм і 30 хибних читань.

**Правило друге.** Форми, про яку MIT-словник не каже нічого, а корпус бачив
**щонайменше п'ять разів** і щонайменше дев'ять читань із десяти однакові. Це
той самий корпус, яким навчали нашу модель, і п'ять збігів у 19 625 реченнях
живого читання — уже не випадок.

Зміряно на еталоні lang-uk (`eval-stress-benchmark.py`, 1 026 речень):

| | було | правило 1 | обидва |
|---|---|---|---|
| точно по словах | 82,2% | 85,3% | 85,9% |
| речень без помилок | 21,6% | 27,4% | 29,0% |
| двозначні слова | 19,9% | 38,9% | 43,0% |
| хибний склад | 1,2% | 2,1% | 2,3% |
| точність серед відповідей | 98,6% | 97,7% | 97,4% |

Ціну видно: з 376 нових відповідей першого правила 280 правильні й 96 хибні
(74%), з 75 відповідей другого — 53 і 22 (71%). Обидва краще за 42% моделі,
і саме тому обмін свідомий. Решту чує читач — одне натискання у вікні правок,
і його наголос старший за будь-який словник.

Пороги другого правила свідомо скупі. На трьох спостереженнях словник дає
86,1% по словах, тобто на 0,2 більше, але платить за це ще 32 хибними
читаннями: доказ «бачено тричі» вже надто тонкий.

Що **не** вертається: форми, яким MIT-словник дає два наголоси (це справжні
варіанти), дефісні сполуки з кількома наголосами й ті десятки тисяч форм, про
які не каже нічого ні MIT-словник, ні корпус. На них словник і далі мовчить —
наприклад, на «копа́є» й «зеле́ні», які чути в «Intermezzo».

Запускається вручну, перед `export-stress-dictionary.py`.
"""
import argparse
import collections
import json
import pathlib
import re
import sys

ACUTE = "́"
VOWELS = set("аеиіоуяюєї")
ALLOWED = set("абвгдежзийклмнопрстуфхцчшщьюяєіїґ'-")
WORD = re.compile(r"(?:[^\W\d_]|́)+(?:[-'’](?:[^\W\d_]|́)+)*", re.U)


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


def reading(form: str, positions: tuple[int, ...]) -> str:
    out = form
    for position in sorted(positions, reverse=True):
        out = out[: position - 1] + "+" + out[position - 1 :]
    return out


def listed(path: pathlib.Path) -> set[str]:
    """Форми зі списку омографів — ті, яких словник не везе."""
    out = set()
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("#") or " = " not in line:
            continue
        form = line.partition(" = ")[0].strip()
        if form and " " not in form:
            out.add(form.lower())
    return out


def repo_votes(path: pathlib.Path) -> dict[str, set[tuple[int, ...]]]:
    """`uk_stress_repo.txt` → {форма: {позиції}}.

    Це MIT-словник `youtube-ukrainian-tts-fix`, зібраний не з ULIF, тож для
    списку омографів він стороння думка, а не те саме джерело вдруге.
    """
    out: dict[str, set[tuple[int, ...]]] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("#") or not line.strip():
            continue
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        out.setdefault(parts[0].lower(), set()).add(positions_of(parts[1]))
    return out


def corpus_votes(path: pathlib.Path) -> dict[str, collections.Counter]:
    """Корпус Open TTS: форма → які наголоси там чути й скільки разів.

    Той самий розбір, що в `mine-stress-corpus.py`: колонка
    `transcription_stressed` з U+0301.
    """
    seen: dict[str, collections.Counter] = collections.defaultdict(collections.Counter)
    for line in path.open(encoding="utf-8"):
        item = json.loads(line)
        for _, marked in item["rows"]:
            for match in WORD.finditer(marked):
                positions, plain = [], []
                for character in match.group(0):
                    if character == ACUTE:
                        positions.append(len(plain))
                    else:
                        plain.append(character)
                form = "".join(plain).lower()
                if not positions or sum(c in VOWELS for c in form) < 2:
                    continue
                if not set(form) <= ALLOWED:
                    continue
                if any(
                    not 1 <= position <= len(form) or form[position - 1] not in VOWELS
                    for position in positions
                ):
                    continue
                if len(positions) > 1 and "-" not in form:
                    continue
                seen[form][tuple(positions)] += 1
    return seen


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
        "--repo",
        type=pathlib.Path,
        default=pathlib.Path.home() / "proj/myVoiceGenerator/data/uk_stress_repo.txt",
        help="MIT-словник youtube-ukrainian-tts-fix: стороння думка про наголос",
    )
    parser.add_argument(
        "--corpus",
        type=pathlib.Path,
        default=root / "build/opentts-rows.jsonl",
        help="кеш корпусу Open TTS; вето, а не свідок",
    )
    parser.add_argument(
        "--least",
        type=int,
        default=5,
        help="скільком спостереженням корпусу віримо без MIT-словника",
    )
    parser.add_argument(
        "--share",
        type=float,
        default=0.9,
        help="яка частка спостережень має бути за одне читання",
    )
    parser.add_argument(
        "--out", type=pathlib.Path, default=root / "Scripts/uk-stress-unlocked.txt"
    )
    args = parser.parse_args()

    for path in (args.ambiguous, args.repo):
        if not path.exists():
            sys.exit(f"Немає джерела: {path}")
    if not args.corpus.exists():
        sys.exit(
            f"Немає кешу корпусу: {args.corpus}\n"
            "Без нього вето не працює, а без вета виходить на 30 хибних читань\n"
            "більше. Спершу: Scripts/mine-stress-corpus.py"
        )

    homographs = listed(args.ambiguous)
    repo = repo_votes(args.repo)
    corpus = corpus_votes(args.corpus)
    print(f"Список омографів: {len(homographs)} форм")
    print(f"MIT-словник: {len(repo)} форм; корпус бачив {len(corpus)} форм")

    def usable(form: str, positions: tuple[int, ...]) -> bool:
        """Наголос один, літери свої, і він справді на голосній."""
        if len(positions) != 1 or not set(form) <= ALLOWED:
            return False
        return positions[0] <= len(form) and form[positions[0] - 1] in VOWELS

    unlocked: dict[str, tuple[int, ...]] = {}
    many = vetoed = from_repo = from_corpus = 0
    for form in sorted(homographs):
        votes = repo.get(form)
        counts = corpus.get(form)
        if votes and len(votes) > 1:
            # Два наголоси в MIT-словнику — це справжні варіанти, не промах
            # списку. Такі лишаємо моделі.
            many += 1
            continue
        if votes:
            positions = next(iter(votes))
            if not usable(form, positions):
                continue
            if counts and counts.most_common(1)[0][0] != positions:
                vetoed += 1
                continue
            unlocked[form] = positions
            from_repo += 1
            continue
        # Правило друге: MIT-словник форми не знає, свідчить сам корпус.
        if not counts:
            continue
        positions, seen_times = counts.most_common(1)[0]
        if seen_times < args.least or seen_times / sum(counts.values()) < args.share:
            continue
        if not usable(form, positions):
            continue
        unlocked[form] = positions
        from_corpus += 1

    print(f"  за MIT-словником: {from_repo}")
    print(f"    корпус не згоден, лишаємо моделі: {vetoed}")
    print(f"    MIT-словник сам вагається: {many}")
    print(f"  за корпусом (≥{args.least} разів, ≥{args.share:.0%}): {from_corpus}")
    print(f"  вертаємо: {len(unlocked)}")

    lines = [
        "# Омографи, яким MIT-словник дає один наголос.",
        "#",
        "# Зроблено `Scripts/unlock-stress-homographs.py`, не редагуйте вручну.",
        "#",
        "# Ці форми стоять у `uk_homographs.txt` злитого проєкту, тож словник їх",
        "# не везе. Але мовчання не означає тиші: наголос тоді ставить модель, і",
        "# зміряно, що на цих самих формах вона вгадує 42% випадків проти 78%",
        "# у MIT-словника. Деталі заміру — у шапці скрипта.",
        "#",
        "# Правило перше: форма є в списку омографів, `uk_stress_repo.txt`",
        "# (MIT, інший матеріал) дає їй рівно один наголос, і корпус Open TTS,",
        "# якщо він цю форму бачив, не називає іншого.",
        "#",
        "# Правило друге: MIT-словник форми не знає, а корпус бачив її",
        "# щонайменше п'ять разів і щонайменше 90% читань однакові.",
        "#",
        "# Формат: `+` перед наголошеною голосною.",
    ]
    for form, positions in unlocked.items():
        lines.append(reading(form, positions))
    args.out.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"Записано: {args.out}")


if __name__ == "__main__":
    main()

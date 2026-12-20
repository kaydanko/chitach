#!/usr/bin/env python3
"""Словник наголосів → ресурс застосунку.

Джерел два, і читаються вони по порядку. Перше —
`build/uk-stress-permissive.txt`, тобто словник myVoiceGenerator, з якого
`Scripts/permissive-stress-dict.py` уже відсіяв усе, що привів Вікісловник
(CC BY-SA 4.0 з 6 грудня 2026 не їде). Друге — `Scripts/uk-stress-corpus.txt`,
видобуте з корпусу Open TTS Ukrainian під Apache 2.0; там лише форми, яких у
першому немає. Порядок важить: де джерела розходяться, виграє перше.

Відсів зроблено окремим кроком, бо він потребує самої трії ULIF і
інтерпретатора myVoiceGenerator, а не лише текстових файлів. Деталі правила
й ціну див. у шапці `permissive-stress-dict.py`.

Омографів не беремо: `uk_homographs.txt` злитого проєкту перелічує форми,
наголос яких вирішує речення. «Ноги» бувають но́ги й ноги́, а речення ми не
розбираємо. Саме тут у застосунку вступає словник користувача: що голос
прочитав не так, те читач виправляє сам.

Регістр у тому списку значущий, і фільтр його читає — див. `Ambiguous`.
Двозначною буває сама власна назва, тоді як загальне слово з таким самим
написанням однозначне, і зводити обидва до нижнього регістру означало
втратити загальне слово ні за що.

Винятків три, і всі читаються останніми, без фільтра двозначності.

`Scripts/uk-stress-variants.txt`: 16 267 форм, які сам список омографів не
вважає двозначними — теги прочитань у них однакові, тобто це одна форма з
двома дозволеними наголосами, а не два різні слова. Правило й ціну див. у
шапці `settle-stress-variants.py`.

`Scripts/uk-stress-homographs.txt`: 50 форм із того списку, де
наголос насправді не вагається (`коли` стоїть там через іменник «коли», якого
в прозі не буває). Воно читається останнім і фільтр двозначності на нього не
діє — ці форми омографи за визначенням. Правило відбору див. у шапці
`mine-stress-corpus.py`: підтверджені двома незалежними ознаками.

`Scripts/uk-stress-unlocked.txt`: 1 583 форми зі списку омографів, яким
MIT-словник `uk_stress_repo.txt` дає рівно один наголос. Нащо: зміряно, що на
цих самих формах модель, коли ми мовчимо, вгадує 42% випадків, а MIT-словник
дає 78%. Деталі заміру — у шапці `unlock-stress-homographs.py`.

Окремо від джерел стоїть `Scripts/uk-stress-fixes.txt` — адресні виправлення,
знайдені бенчмарком. Він читається **після** всього й **перебиває**: це
єдиний файл у збірці, який не додає форму, а виправляє її.

Запускається вручну, коли словник оновили: він оновлюється разом із версією
застосунку (див. PLAN-TTS.md), а не сам собою. Застосунок нічого не тягне з
мережі — на екрані підтримки написано «без збору даних».

    ~/proj/myVoiceGenerator/.venv/bin/python Scripts/permissive-stress-dict.py
    Scripts/export-stress-dictionary.py [--source ШЛЯХ] [--extra ШЛЯХ ...]
                                        [--ambiguous ШЛЯХ] [--settled ШЛЯХ]
                                        [--fixes ШЛЯХ] [--out ШЛЯХ]

Вихід — `Sources/Resources/uk-stress.bin.xz`, його й комітимо. Розпаковує
його `Scripts/unpack-stress-dictionary.py` під час збірки: у git лежить 1,7 МБ,
у застосунку 14 МБ, і шукати в ньому можна прямо на диску, без читання в
пам'ять.

Формат придумано тут, бо готового не підходить. `marisa_trie`, яким
користується myVoiceGenerator, тягнув би C++-залежність у застосунок, а
звичайний JSON чи plist означав би 2,8 млн рядків у пам'яті на кожну книгу.

Будова: форми відсортовано й поділено на блоки по 64. У блоці перший ключ
лежить повністю, кожен наступний — як «скільки літер спільних із попереднім»
плюс хвіст. Українські словоформи сусідять довгими спільними початками
(абияка, абияке, абиякий), тож хвости короткі. Окремо лежить перший ключ
кожного блоку: по них іде двійковий пошук, далі розкодовується один блок.

Літери кладемо по байту, а не в UTF-8: у словнику 73 різні символи, а кирилиця
в UTF-8 займає два байти на літеру. Це рівно половина розміру.

Наголос зберігаємо так само, як ULIF і myVoiceGenerator: номер **самої
наголошеної голосної**, рахуючи символи з одиниці (`р+уки` → 2, бо «у» друга).
Не номер складу й не символ після голосної: переведення між двома
конвенціями — найкоротший шлях посадити помилку в кожне слово (PLAN-TTS.md
про це попереджає).

В українському слові наголос один. Кілька позицій буває лише в дефісних
сполуках, бо це кілька слів: «аби-аби» → (3, 7), «абразивно-кавітаційна» →
(6, 18). Слів без дефіса з двома позиціями в джерелі немає жодного — перевірено.
"""
import argparse
import lzma
import pathlib
import struct
import sys

MAGIC = b"CHSTRS01"
BLOCK = 64
VOWELS = "аеиіоуяюєї"

# Усе, що не тут, — сміття в джерелі: `Ахташnew`, `цукрозамі#нник`,
# `П6тік-на-Дубецькому`, латинська `c` в `банcурі`. Таких форм ~170 на 2,8 млн,
# і кожна дала б неправильне читання.
ALLOWED = set(
    "абвгдежзийклмнопрстуфхцчшщьюяєіїґ"
    "АБВГДЕЖЗИЙКЛМНОПРСТУФХЦЧШЩЬЮЯЄІЇҐ"
    "'-"
)


class Ambiguous:
    """Форми, де наголос вирішує речення, — з тим регістром, що в джерелі.

    `uk_homographs.txt` пише ключі так, як вони трапляються, і розрізняє
    регістр навмисне: «верби» й «Верби» стоять там двома окремими рядками, бо
    це різні двозначності. Малий ключ — вагається саме загальне слово
    («ноги» — но́ги й ноги́). Великий без малого двійника — вагається лише
    власна назва («Верба» — село Ве́рба й прізвище Верба́), а загальне слово
    при цьому однозначне: джерело дає йому рівно одне читання.

    Тому звести все до нижнього регістру означало б віддати загальне слово за
    власну назву. Так і було до 20 грудня 2026, і коштувало це 1 646 форм. У
    словнику не стало «верба́», «вербу́», «вербі́», «вербо́ю» — лишилися самі
    «ве́рбам», «ве́рбах», «ве́рб'я», — і не стало всієї однини «ца́рина»,
    «ца́рини», «ца́рину», «ца́рині» при наявній множині «ца́рин», «ца́ринам»,
    «ца́ринах». Парадигма рвалася посередині, а причина була не в наголосі, а
    у великій літері сусіднього рядка.

    Правило тепер таке. Форму не беремо, якщо вона збігається з ключем
    літера в літеру, або якщо її нижній регістр збігається з ключем, який у
    джерелі написано суцільно малими. Друга половина потрібна через початок
    речення: там з великої літери стоїть будь-яке слово, тож «Ноги» — та сама
    двозначність, що «ноги».

    Чого правило свідомо не робить: воно не глушить загальне слово, коли
    двозначна лише власна назва. Застосунок шукає слово в кількох регістрах
    (`StressDictionary.candidates`), тож мала «верба» в словнику відповідає й
    на «Верба». Для власної назви це здогад — але джерело й так не каже, яке з
    двох її читань правильне, тобто вибір був між здогадом словника й здогадом
    моделі, а він удвічі гірший (див. шапку `unlock-stress-homographs.py`).
    Загальне ж слово дістає певність, і в прозі воно трапляється частіше.
    """

    def __init__(self, keys: list[str]) -> None:
        self.exact = frozenset(keys)
        # Ключі, написані в джерелі суцільно малими: вагається саме загальне
        # слово, тож і його великий двійник на початку речення теж.
        self.common = frozenset(key for key in keys if key == key.lower())

    def __contains__(self, form: str) -> bool:
        return form in self.exact or form.lower() in self.common

    def __len__(self) -> int:
        return len(self.exact)


def positions_of(reading: str) -> tuple[int, ...]:
    """`р+уки` → (2,): номер самої наголошеної голосної, з одиниці.

    Дзеркало `positions_of` із myVoiceGenerator/uk_homographs.py.
    """
    out, n, pending = [], 0, False
    for ch in reading:
        if ch == "+":
            pending = True
            continue
        n += 1
        if pending and ch.lower() in VOWELS:
            out.append(n)
        pending = False
    return tuple(out)


def one_stress_per_word(form: str, positions: tuple[int, ...]) -> bool:
    """Чи не припало двох наголосів на одне слово.

    В українському слові наголос один, тож кілька позицій виправдані лише в
    дефісній сполуці — по одній на частину. У джерелі (ULIF через
    `ukrainian-word-stress`) таких рядків 345: `в+ид+имо-нев+ид+имо`,
    `в+одно-пов+ітр+яна`, `Ба+ян-Х+онг+ор`. Яка з двох позицій правильна,
    звідти не видно, а вгадати означало б вимовити слово неправильно з повною
    упевненістю. Тому такі форми не беремо зовсім: голос вгадає сам, як
    вгадував досі.
    """
    boundaries = [index for index, ch in enumerate(form, start=1) if ch == "-"]
    counts: dict[int, int] = {}
    for position in positions:
        part = sum(1 for boundary in boundaries if boundary < position)
        counts[part] = counts.get(part, 0) + 1
    return all(count == 1 for count in counts.values())


def read_sources(
    primary: pathlib.Path,
    extras: list[pathlib.Path],
    ambiguous: Ambiguous | None = None,
    settled: tuple[pathlib.Path, ...] = (),
    fixes: pathlib.Path | None = None,
) -> list[tuple[str, tuple[int, ...]]]:
    """Основне джерело, тоді дозвільні, тоді вернені омографи, тоді виправлення.

    Порядок важить: якби дозвільні джерела читалися перед основним, вони
    перебивали б його там, де він має рацію, а зміряна точність 99,61% саме
    в нього. Вернені омографи читаються останніми й без фільтра двозначності:
    вони в тому списку й стоять, тому інакше не доїхали б.

    Виправлення — єдине джерело з правом перебивати. Решта лише додає форми,
    яких ще немає; воно міняє наголос тим, що вже приїхали.
    """
    entries: dict[str, tuple[int, ...]] = {}
    read_into(entries, primary, ambiguous)
    for path in extras:
        before = len(entries)
        read_into(entries, path, ambiguous)
        print(f"    з них нових: {len(entries) - before}")
    for path in settled:
        before = len(entries)
        read_into(entries, path)
        print(f"    з них нових: {len(entries) - before}")
    if fixes is not None:
        before = len(entries)
        read_into(entries, fixes, replace=True)
        print(f"    з них нових: {len(entries) - before}, решта виправлено")
    return sorted(entries.items())


def read_into(
    entries: dict[str, tuple[int, ...]],
    path: pathlib.Path,
    ambiguous: Ambiguous | None = None,
    replace: bool = False,
) -> None:
    skipped_junk = skipped_phrase = skipped_unstressed = skipped_double = 0
    skipped_ambiguous = 0
    added = 0

    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        # `uk_stress_repo.txt` лежить таблицею: форма, читання, джерело, частина
        # мови, «омограф». Решта джерел — по читанню на рядок. П'яту колонку
        # тут не читаємо: вона позначає збіг форм між лемами, а не розбіжність
        # наголосу, і хто справді двозначний, вирішує
        # `Scripts/mine-stress-corpus.py` за доказом із корпусу.
        if "\t" in line:
            line = line.split("\t")[1].strip()
        form = line.replace("+", "")
        if ambiguous is not None and form in ambiguous:
            skipped_ambiguous += 1
            continue
        # Багатослівні записи («а кап+ела») читалці ні до чого: вона дивиться
        # слово за словом, а шукати словосполуки означало б інший алгоритм.
        if " " in form:
            skipped_phrase += 1
            continue
        if not set(form) <= ALLOWED:
            skipped_junk += 1
            continue
        positions = positions_of(line)
        if not positions:
            # Таких 6 533. У myVoiceGenerator вони теж вважаються промахом.
            skipped_unstressed += 1
            continue
        if max(positions) > 127 or len(form) > 255:
            skipped_junk += 1
            continue
        if not one_stress_per_word(form, positions):
            skipped_double += 1
            continue
        added += 1
        if replace:
            entries[form] = positions
        else:
            entries.setdefault(form, positions)

    print(
        f"  {path.name}: прочитано {added} форм; "
        f"відкинуто: словосполук {skipped_phrase}, без наголосу {skipped_unstressed}, "
        f"сміття {skipped_junk}, з двома наголосами в одному слові {skipped_double}, "
        f"двозначних {skipped_ambiguous}"
    )


def pack(entries: list[tuple[str, tuple[int, ...]]]) -> bytes:
    alphabet = sorted({ch for form, _ in entries for ch in form})
    if len(alphabet) > 255:
        sys.exit("Більше 255 різних літер — байта на літеру вже не досить.")
    code = {ch: i + 1 for i, ch in enumerate(alphabet)}

    body = bytearray()
    body_index = [0]
    first_keys = bytearray()
    keys_index = [0]

    for start in range(0, len(entries), BLOCK):
        block = entries[start : start + BLOCK]
        first_keys += bytes(code[ch] for ch in block[0][0])
        keys_index.append(len(first_keys))

        previous = ""
        for form, positions in block:
            shared = 0
            if previous:
                limit = min(len(previous), len(form), 255)
                while shared < limit and previous[shared] == form[shared]:
                    shared += 1
            tail = bytes(code[ch] for ch in form[shared:])
            body.append(shared)
            # Наголоси: старший біт означає «є наступний».
            for k, position in enumerate(positions):
                last = k == len(positions) - 1
                body.append(position if last else position | 0x80)
            body.append(len(tail))
            body += tail
            previous = form
        body_index.append(len(body))

    blocks = len(body_index) - 1
    header = struct.pack(
        "<8sIIHH",
        MAGIC,
        len(entries),
        blocks,
        BLOCK,
        len(alphabet),
    )
    alphabet_bytes = "".join(alphabet).encode()

    # Спершу складаємо все, потім ставимо зсуви: інакше зсуви залежали б від
    # власної довжини.
    offsets_size = 5 * 4
    cursor = len(header) + offsets_size + 2 + len(alphabet_bytes)
    keys_offset = cursor
    cursor += len(first_keys)
    keys_index_offset = cursor
    cursor += 4 * len(keys_index)
    body_offset = cursor
    cursor += len(body)
    body_index_offset = cursor
    cursor += 4 * len(body_index)

    out = bytearray()
    out += header
    out += struct.pack(
        "<IIIII", keys_offset, keys_index_offset, body_offset, body_index_offset, cursor
    )
    out += struct.pack("<H", len(alphabet_bytes))
    out += alphabet_bytes
    out += first_keys
    out += struct.pack(f"<{len(keys_index)}I", *keys_index)
    out += body
    out += struct.pack(f"<{len(body_index)}I", *body_index)
    assert len(out) == cursor, (len(out), cursor)
    return bytes(out)


def main() -> None:
    root = pathlib.Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--source",
        type=pathlib.Path,
        default=root / "build/uk-stress-permissive.txt",
        help="словник myVoiceGenerator після permissive-stress-dict.py",
    )
    parser.add_argument(
        "--extra",
        type=pathlib.Path,
        nargs="*",
        default=[root / "Scripts/uk-stress-corpus.txt"],
        help="дозвільні джерела, дають лише форми, яких немає в основному",
    )
    parser.add_argument(
        "--ambiguous",
        type=pathlib.Path,
        default=pathlib.Path.home() / "proj/myVoiceGenerator/data/uk_homographs.txt",
        help="форми, де наголос вирішує речення; не беремо з жодного джерела",
    )
    parser.add_argument(
        "--settled",
        type=pathlib.Path,
        nargs="*",
        default=[
            root / "Scripts/uk-stress-homographs.txt",
            root / "Scripts/uk-stress-variants.txt",
            root / "Scripts/uk-stress-unlocked.txt",
        ],
        help="омографи, де наголос не вагається; читаються без фільтра",
    )
    parser.add_argument(
        "--fixes",
        type=pathlib.Path,
        default=root / "Scripts/uk-stress-fixes.txt",
        help="адресні виправлення; читаються останніми й перебивають",
    )
    parser.add_argument(
        "--out", type=pathlib.Path, default=root / "Sources/Resources/uk-stress.bin.xz"
    )
    args = parser.parse_args()

    if not args.source.exists():
        sys.exit(
            f"Немає джерела: {args.source}\n"
            "Спершу відсійте Вікісловник:\n"
            "  ~/proj/myVoiceGenerator/.venv/bin/python "
            "Scripts/permissive-stress-dict.py"
        )
    for path in args.extra:
        if not path.exists():
            sys.exit(f"Немає джерела: {path}")

    print(f"Основне джерело: {args.source}")
    print("Дозвільні джерела:")
    for path in args.extra:
        print(f"  {path}")
    ambiguous = Ambiguous(
        [
            line.partition(" = ")[0].strip()
            for line in args.ambiguous.read_text(encoding="utf-8").splitlines()
            if " = " in line and not line.startswith("#")
        ]
    )
    print(
        f"Омографів (не везем): {len(ambiguous)} з {args.ambiguous.name}; "
        f"з них загальних слів {len(ambiguous.common)}"
    )

    print("Вернені омографи:")
    for path in args.settled:
        print(f"  {path}")
    fixes = args.fixes if args.fixes and args.fixes.exists() else None
    print(f"Виправлення: {fixes or 'немає'}")
    entries = read_sources(args.source, args.extra, ambiguous, args.settled, fixes)
    print(f"  разом {len(entries)} форм")
    blob = pack(entries)
    squeezed = lzma.compress(blob, preset=9 | lzma.PRESET_EXTREME)

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_bytes(squeezed)
    print(f"  розпакований {len(blob)/1e6:.1f} МБ, у git {len(squeezed)/1e6:.2f} МБ")
    print(f"Записано: {args.out}")


if __name__ == "__main__":
    main()

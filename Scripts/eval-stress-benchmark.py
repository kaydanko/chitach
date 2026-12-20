#!/usr/bin/env python3
"""Міряє наш словник наголосів проти чужого еталона.

Еталон — `Scripts/uk-stress-benchmark.csv`: 1 026 речень, наголоси розставив
носій мови вручну, сам набір опублікований з роботою Senyk et al., UNLP 2025
(Apache 2.0, див. THIRD_PARTY_LICENSES.md). Потрібен він тому, що наші власні
проби на «Intermezzo» міряють покриття, а не правильність: де словник мовчить,
ми не знаємо, чи він мовчить слушно.

Метрики ті самі, що в таблиці 2 статті, тож числа можна ставити поряд із
чужими системами. Слова з однією голосною не рахуються — наголос у них один
можливий. Пропуск рахується за помилку: це суворо, але чесно, бо в
застосунку слово без позначки читає рушій на свій розсуд.

    Scripts/eval-stress-benchmark.py

Міряється **застосунок**, а не словник: тут ті самі три кроки, що в
`StressLookup.resolve` — відмінок із сусіднього слова, тоді словник, у якому
на початку речення мала літера старша за велику. Словника читача немає, бо
його наповнює читач. Де правило живе у двох місцях (переліки прийменників і
закінчень), обидва підписані посиланням одне на одне.

Зміряно 8 грудня 2026, на словнику 2 822 660 форм:

    точно як еталон    87,0%  (у статті: Word Stress Skip 86,0%, First 88,7%)
    речень без помилок 33,0%  (32,5% / 41,5%)
    двозначні          50,5%  (42,3% / 64,3%)
    однозначні         91,6%  (98,6%)
    точність відповідей 97,8%

Шлях сюди, по кроках:

| | слова | речення | двозначні | хибно | мовчимо |
|---|---|---|---|---|---|
| 6 грудня, до повернення варіантів | 81,1% | 19,6% | 15,4% | 0,8% | 18,1% |
| + `settle-stress-variants.py` | 82,2% | 21,6% | 19,9% | 1,2% | 16,6% |
| + `unlock-stress-homographs.py` | 85,8% | 28,4% | 42,0% | 2,2% | 12,0% |
| + мала літера на початку речення | 85,8% | 28,3% | 42,0% | 2,2% | 12,0% |
| + відмінок із сусіднього слова | 86,0% | 29,1% | 44,1% | 2,1% | 11,8% |
| + згода прикметника з іменником | 86,4% | 30,5% | 46,9% | 2,1% | 11,5% |
| + число з сусіднього слова | 86,8% | 32,5% | 50,4% | 1,9% | 11,3% |
| + регістр у фільтрі двозначності | 87,0% | 33,0% | 50,5% | 2,0% | 11,0% |

Мала літера на початку речення в цій таблиці не видно, бо вона зачіпає десять
слів на 9 455: сім виправляє («Сере́д них» → «Се́ред них», «Ме́ні» → «Мені́»,
«Сі́рники» → «Сірники́»), трьох псує — там на початку речення справді стояла
власна назва («Байра́к» прочитається «байра́к»). Лишаємо: прийменник чи
займенник, якому наголос забрав рідкісний топонім, трапляється в прозі
частіше за топонім на початку речення.

Рядок про число з сусіднього слова — єдиний крок, де хибних читань стало
**менше**, а не більше: три нові підказки («ці ві́кна», «вели́кі ві́кна»,
«ві́кна були́») забирають слово в словника саме там, де той помилявся на
омографі числа.

Останній рядок — виправлений фільтр двозначності (`Ambiguous` в
`export-stress-dictionary.py`): він перестав глушити загальне слово за власну
назву з тим самим написанням, і словник побільшав на 1 391 форму. На еталоні
26 слів вийшли з мовчання: 22 правильно, 4 хибно. Жодне слово, на яке словник
відповідав раніше, відповіді не змінило. Усі чотири втрати — власні назви,
яким мала літера віддала своє читання («Франко́» → «фра́нко», «Ломе́» →
«ло́ме», «Август», «Буше»), тобто рівно та ціна, яку описує `Ambiguous`.
85% влучань серед нових відповідей — найкраще співвідношення в цій таблиці.

Хибних читань за цей тиждень стало втричі більше, і це свідомо. Мовчання не
означає тиші: наголос тоді ставить модель, і зміряно, що на тих самих формах
вона вгадує 42% випадків проти 74–78% у словника (див. шапку
`unlock-stress-homographs.py`). Решту чує читач — одне натискання у вікні
правок, і його наголос старший за будь-який словник.
"""
import collections
import csv
import pathlib
import sys
import unicodedata

ROOT = pathlib.Path(__file__).resolve().parent.parent
BENCHMARK = ROOT / "Scripts/uk-stress-benchmark.csv"
DICTIONARY = ROOT / "Sources/Resources/uk-stress.bin"
CASES = ROOT / "Sources/Resources/uk-homograph-cases.txt"
ADJECTIVES = ROOT / "Sources/Resources/uk-adjective-nouns.txt"

VOWELS = set("аеєиіїоуюя")
# Акут і «+» мусять входити в слово явно: за Unicode вони не літери, тож
# наївна межа слова ріже слово **рівно на наголосі**. Пастка зміряна, див.
# PLAN-TTS.md.
WORD_CHARACTERS = "+-'’́"


def words(text):
    """Слова речення разом зі знаками наголосу."""
    return [token for token, _, _, _ in tokens(text)]


def tokens(text):
    """Слова разом із тим, що для наголосу важить не менше за саме слово.

    Повертає четвірки: слово, чи стоїть воно на початку речення, попереднє
    слово й наступне — обидва лише тоді, коли між ними сама білизна. Початок
    речення потрібен великій літері (там вона нічого не означає), попереднє
    слово — омографам відмінка, наступне — омографам «прикметник ⟷ іменник».
    За комою чи тире починається інша частина речення, і сусід там уже не
    сусід. Дзеркало того, що робить `PiperTokenizer.marked`.
    """
    found, current = [], ""
    sentence_start, previous, joined = True, None, True

    def flush():
        nonlocal current, sentence_start, previous, joined
        word = current.strip("-'’")
        current = ""
        if not any(character.isalpha() for character in word):
            return
        if joined and found:
            found[-1][3] = word
        found.append([word, sentence_start, previous, ""])
        sentence_start = False
        previous = word
        joined = True

    for character in text:
        if character.isalpha() or character in WORD_CHARACTERS:
            current += character
            continue
        flush()
        if not character.isspace():
            # Розділовий знак — і сусід уже не сусід, ні той, ні той.
            previous = None
            joined = False
        if character in ".!?…:;":
            sentence_start = True
    flush()
    return [tuple(row) for row in found]


def split_stress(token):
    """`соба+ка` → (`собака`, (4,)): «+» в еталоні стоїть після голосної."""
    letters, positions = [], []
    for character in token:
        if character == "+":
            if letters:
                positions.append(len(letters))
        else:
            letters.append(character)
    return "".join(letters), tuple(sorted(positions))


def syllables(word):
    return sum(character in VOWELS for character in word.lower())


def load_dictionary(path):
    """Той самий формат, що розбирає `StressDictionary.swift`."""
    import struct

    buffer = path.read_bytes()
    _, count, blocks, _, alphabet_length = struct.unpack_from("<8sIIHH", buffer, 0)
    offset = struct.calcsize("<8sIIHH")
    _, _, body, body_index, _ = struct.unpack_from("<IIIII", buffer, offset)
    offset += struct.calcsize("<IIIII")
    (alphabet_bytes,) = struct.unpack_from("<H", buffer, offset)
    offset += 2
    characters = [""] + list(buffer[offset:offset + alphabet_bytes].decode())
    assert len(characters) == alphabet_length + 1
    index = struct.unpack_from(f"<{blocks + 1}I", buffer, body_index)

    forms = {}
    for block in range(blocks):
        position, end = body + index[block], body + index[block + 1]
        previous = ""
        while position < end:
            shared = buffer[position]
            position += 1
            stresses = []
            while True:
                byte = buffer[position]
                position += 1
                stresses.append(byte & 0x7F)
                if not byte & 0x80:
                    break
            tail_length = buffer[position]
            position += 1
            tail = "".join(characters[c] for c in buffer[position:position + tail_length])
            position += tail_length
            form = previous[:shared] + tail
            forms[form] = tuple(sorted(stresses))
            previous = form
    assert len(forms) == count, (len(forms), count)
    return forms


def lookup(forms, word, at_sentence_start=False):
    """Порядок варіантів той самий, що в `StressDictionary.candidates`.

    На початку речення мала літера йде першою: велика там нічого не означає,
    а власна назва з таким самим написанням забирала наголос собі («Сере́д
    них» замість «Се́ред них»).
    """
    lower = word.lower()
    titled = lower[:1].upper() + lower[1:] if lower else lower
    order = (lower, word) if at_sentence_start else (word, lower)
    for candidate in order + (word.capitalize(), titled):
        if candidate in forms:
            return forms[candidate]
    return None


# Підказки з сусіднього слова — дзеркало `HomographCases.swift`. Переліки
# мусять бути однакові: бенчмарк міряє застосунок, а не свою копію правила.
GENITIVE_PREPOSITIONS = {
    "без", "біля", "близько", "вздовж", "внаслідок", "від", "довкола", "для",
    "до", "з", "заради", "задля", "замість", "з-за", "з-поза", "з-поміж",
    "з-під", "зверх", "зі", "ззаду", "із", "кінець", "коло", "край",
    "навколо", "навкруг", "навкруги", "обабіч", "обік", "окрім", "опріч",
    "осторонь", "поблизу", "побіля", "поверх", "посеред", "після", "проти",
    "протягом", "серед", "спереду", "уздовж", "унаслідок", "упродовж", "щодо",
}
PLURAL_VERB_ENDINGS = (
    "ли", "лись", "лися", "ють", "ються", "ать", "аться", "ять", "яться",
    "уть", "уться",
)
PLURAL_DETERMINERS = {
    "всі", "ваші", "деякі", "жодні", "інші", "котрі", "мої", "наші",
    "обидва", "обидві", "самі", "свої", "такі", "ті", "твої", "усі",
    "численні", "які", "їхні", "ці",
}


def plain(word):
    """Слово без наголосу й з одним видом апострофа, у малому регістрі."""
    out = word.lower().replace("+", "").replace("́", "")
    for apostrophe in "’ʼ`":
        out = out.replace(apostrophe, "'")
    return out


def is_plural_adjective(word, forms):
    """Прикметник у називному множини — за словником, не за закінченням.

    Закінчення `-і` носять і прикметник у множині («вели́кі ві́кна»), і
    іменник у місцевому однини («на бе́резі річки́»), а підказки в них
    протилежні. Розрізняє їх чоловіча однина: «вели́кий» у словнику є,
    «березий» немає.
    """
    if len(word) <= 3 or not word.endswith("і"):
        return False
    stem = word[:-1]
    return (stem + "ий") in forms or (stem + "ій") in forms


def is_plural_predicate(following):
    """Присудок у множині після підмета: «ві́кна були́», «річки́ течу́ть».

    Велика літера посеред речення означає власну назву, а не присудок:
    «прито́к річки́ Во́рскли» — «Ворскли» теж на «-ли». Чотири літери тут
    дозволено (перед словом поріг більший) заради «були» — найчастішого
    присудка множини; небезпечний сполучник «коли» виключено.
    """
    if following[:1].isupper():
        return False
    word = plain(following)
    if word == "коли":
        return False
    return len(word) > 3 and word.endswith(PLURAL_VERB_ENDINGS)


def hint(previous, following=None, forms=()):
    """Що кажуть сусіди про відмінок і число: `gen`, `plur` або `None`.

    Попереднє слово питаємо першим: воно знає відмінок («до земл+і»), а
    наступне — лише число («земл+і лежать»).
    """
    if previous is not None:
        word = plain(previous)
        if word in GENITIVE_PREPOSITIONS:
            return "gen"
        if word in PLURAL_DETERMINERS:
            return "plur"
        if len(word) > 4 and word.endswith(("ого", "ої")):
            return "gen"
        if len(word) > 4 and word.endswith(("их", "ими")):
            return "plur"
        if len(word) > 4 and word.endswith(PLURAL_VERB_ENDINGS):
            return "plur"
        if is_plural_adjective(word, forms):
            return "plur"
    if following and is_plural_predicate(following):
        return "plur"
    return None


def load_cases(path):
    """`uk-homograph-cases.txt` → {форма: {gen: позиція, plur: позиція}}."""
    if not path.exists():
        return {}
    out = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("#") or not line.strip():
            continue
        columns = line.split("\t")
        if len(columns) != 3:
            continue
        out[columns[0]] = {"gen": (int(columns[1]),), "plur": (int(columns[2]),)}
    return out


# Згода з наступним словом — дзеркало `AdjectiveAgreement.swift`. Таблиці
# мусять бути однакові: бенчмарк міряє застосунок, а не свою копію правила.
CONSONANTS = "бвгґджзйклмнпрстфхцчшщь"

# Закінчення прикметника → чим може закінчуватись іменник, якого він
# означає. "" значить «приголосний або нульове закінчення».
AGREEMENT = (
    ("ього", ("а", "я", "у", "ю")),
    ("ого", ("а", "я", "у", "ю")),
    ("ьому", ("ові", "еві", "єві", "у", "ю", "і", "ї")),
    ("ому", ("ові", "еві", "єві", "у", "ю", "і", "ї")),
    ("ьої", ("и", "і", "ї")),
    ("ої", ("и", "і", "ї")),
    ("ою", ("ою", "ею", "ю")),
    ("ею", ("ою", "ею", "ю")),
    ("ими", ("ами", "ями", "ми")),
    ("іми", ("ами", "ями", "ми")),
    ("их", ("ів", "їв", "ей", "ах", "ях", "")),
    ("іх", ("ів", "їв", "ей", "ах", "ях", "")),
    ("им", ("ом", "ем", "єм", "ям", "ам")),
    ("ім", ("ом", "ем", "єм", "ям", "ам")),
    ("ий", ("", "о", "а")),
    ("ій", ("", "о", "а")),
    ("ї", ("и", "і", "ї", "а", "я")),
    ("і", ("и", "і", "ї", "а", "я")),
    ("е", ("о", "е", "я")),
    ("є", ("о", "е", "я")),
    ("у", ("у", "ю", "")),
    ("ю", ("у", "ю", "")),
    ("а", ("а", "я", "")),
    ("я", ("а", "я", "")),
)

# Присвійні прикметники: «автор+ів собака», «матер+ин дім». Закінчення в них
# нульове, тож до таблиці вище вони не підходять, а сплутати їх є з чим:
# «-ів» це ще й родовий множини іменника.
POSSESSIVE = ("ів", "їв", "ин", "ін")

# Закінчення, які видають прикметник: слово з таким не буває головним
# іменником сполуки.
ADJECTIVE_ENDINGS = ("ого", "ої", "ому", "ий", "ій", "им", "ім", "их", "іх",
                     "ими", "іми", "ою", "ею")

# Службові слова: іменником не бувають, згоди з ними немає.
FUNCTION_WORDS = set("""
а аби але б би бо в вам вас вже ви від все вона вони воно ж з за же й коли
крім ледве мене мені між на навіть над не ні ну о об од окрім от отже перед
під після по при про та так також те тебе ти то тож тощо у хоч хоча це цей
через чи що щоб як якби якщо я ще його її їм їх нам нас
""".split())


def agrees(adjective, following):
    """Чи може `following` бути іменником, якого означає `adjective`."""
    if not following or following in FUNCTION_WORDS:
        return False
    if adjective.endswith(POSSESSIVE):
        if following.endswith(ADJECTIVE_ENDINGS):
            return False
        return following[-1] in CONSONANTS or following.endswith(("а", "о", "я"))
    for ending, allowed in AGREEMENT:
        if adjective.endswith(ending):
            return any(
                (following[-1] in CONSONANTS) if one == "" else following.endswith(one)
                for one in allowed
            )
    return False


def load_adjective_nouns(path):
    """`uk-adjective-nouns.txt` → {форма: (прикметник, іменник)}."""
    if not path.exists():
        return {}
    out = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("#") or not line.strip():
            continue
        columns = line.split("\t")
        if len(columns) != 3:
            continue
        out[columns[0]] = ((int(columns[1]),), (int(columns[2]),))
    return out


def main():
    if not BENCHMARK.exists():
        sys.exit(f"Немає еталона {BENCHMARK}")
    if not DICTIONARY.exists():
        sys.exit(f"Немає словника {DICTIONARY}. Зробити: Scripts/unpack-stress-dictionary.py")

    forms = load_dictionary(DICTIONARY)
    cases = load_cases(CASES)
    adjectives = load_adjective_nouns(ADJECTIVES)
    sentences = [
        unicodedata.normalize("NFC", row["StressedSentence"])
        for row in csv.DictReader(BENCHMARK.open(encoding="utf-8"))
    ]

    # Двозначність беремо з самого еталона: форма, яку носій наголосив у різних
    # реченнях по-різному. Так не треба вірити чужому списку омографів, і саме
    # ці 309 форм стаття називає своїми 296 — ми рахуємо ще й дефісні сполуки.
    patterns = collections.defaultdict(set)
    for sentence in sentences:
        for token in words(sentence):
            word, stresses = split_stress(token)
            if syllables(word) >= 2 and stresses:
                patterns[word.lower()].add(stresses)
    ambiguous = {w for w, p in patterns.items() if len(p) > 1}

    tally = collections.Counter()
    mistakes = collections.Counter()
    sentences_total = sentences_clean = 0

    for sentence in sentences:
        clean, counted = True, False
        for token, at_sentence_start, previous, after in tokens(sentence):
            following = plain(after)
            word, gold = split_stress(token)
            if syllables(word) < 2 or not gold:
                continue
            counted = True
            lower = word.lower()
            group = "двозначні" if lower in ambiguous else "однозначні"
            tally["усі"] += 1
            tally[group] += 1

            # Той самий ланцюжок, що в застосунку (`StressLookup.resolve`):
            # спершу відмінок із сусіднього слова, тоді словник. Словника
            # читача тут немає — його наповнює читач у себе.
            ours = None
            pair = cases.get(plain(word))
            if pair:
                kind = hint(previous, after, forms)
                if kind:
                    ours = pair[kind]
                    tally["за сусідом"] += 1
            if ours is None:
                pair = adjectives.get(plain(word))
                if pair:
                    ours = pair[0] if agrees(plain(word), following) else pair[1]
                    tally["за згодою"] += 1
            if ours is None:
                ours = lookup(forms, word, at_sentence_start)
            if ours is None:
                tally["мовчимо"] += 1
                tally[group + " мовчимо"] += 1
                clean = False
                continue
            tally["відповів"] += 1
            tally[group + " відповів"] += 1
            if ours == gold:
                tally["точно"] += 1
                tally[group + " точно"] += 1
            elif set(ours) <= set(gold):
                # Еталон позначив кілька дозволених наголосів, ми один із них.
                tally["точно"] += 1
                tally[group + " точно"] += 1
            else:
                tally["хибно"] += 1
                tally[group + " хибно"] += 1
                clean = False
                variant = "  [вільний варіант]" if lower in ambiguous else ""
                mistakes[f"{lower}: наш {ours}, еталон {gold}{variant}"] += 1
        if counted:
            sentences_total += 1
            sentences_clean += clean

    def share(part, whole):
        return f"{100 * part / whole:5.1f}%" if whole else "    —"

    total = tally["усі"]
    print(f"еталон: {sentences_total} речень, {total} слів із двома й більше голосними")
    print(f"двозначних форм у ньому: {len(ambiguous)}\n")
    print(f"  точно як еталон            {share(tally['точно'], total)}   Word-Level Accuracy")
    print(f"  речень без жодної помилки  {share(sentences_clean, sentences_total)}   Sentence-Level Accuracy")
    print(f"  хибний склад               {share(tally['хибно'], total)}")
    print(f"  мовчимо                    {share(tally['мовчимо'], total)}")
    print(f"  точність серед відповідей  {share(tally['точно'], tally['відповів'])}")
    print(
        f"  з них вирішив сусід        {share(tally['за сусідом'], total)}"
        f"   ({tally['за сусідом']} слів, омографи відмінка)"
    )
    print(
        f"  з них вирішила згода       {share(tally['за згодою'], total)}"
        f"   ({tally['за згодою']} слів, прикметник ⟷ іменник)\n"
    )
    for group in ("двозначні", "однозначні"):
        print(
            f"  {group} ({tally[group]}): відповів {share(tally[group + ' відповів'], tally[group])},"
            f" точно {share(tally[group + ' точно'], tally[group])},"
            f" хибно {share(tally[group + ' хибно'], tally[group])}"
        )
    print("\nнайчастіші хибні:")
    for mistake, count in mistakes.most_common(15):
        print(f"  {mistake}  ×{count}")


if __name__ == "__main__":
    main()

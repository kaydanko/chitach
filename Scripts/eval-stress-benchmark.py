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

Зміряно 6 грудня 2026 на словнику 2 819 859 форм, після того як
`settle-stress-variants.py` вернув 16 267 «омографів», які такими не були:

    точно як еталон    82,2%  (у статті: Word Stress Skip 86,0%, First 88,7%)
    речень без помилок 21,6%  (32,5% / 41,5%)
    двозначні          19,9%  (42,3% / 64,3%)
    однозначні         90,0%  (98,6%)
    точність відповідей 98,6%

До того, на 2 803 542 формах: 81,1% / 19,6% / 15,4% / 89,3% при точності
99,0%. Тобто півтора пункту мовчання стали пунктом правильних читань і
0,4 пункту хибних — свідомий обмін, бо мовчання тепер означає не «Леся все
одно не почує наголос», а «нехай вгадає Piper».
"""
import collections
import csv
import pathlib
import sys
import unicodedata

ROOT = pathlib.Path(__file__).resolve().parent.parent
BENCHMARK = ROOT / "Scripts/uk-stress-benchmark.csv"
DICTIONARY = ROOT / "Sources/Resources/uk-stress.bin"

VOWELS = set("аеєиіїоуюя")
# Акут і «+» мусять входити в слово явно: за Unicode вони не літери, тож
# наївна межа слова ріже слово **рівно на наголосі**. Пастка зміряна, див.
# PLAN-TTS.md.
WORD_CHARACTERS = "+-'’́"


def words(text):
    """Слова речення разом зі знаками наголосу."""
    found, current = [], ""
    for character in text:
        if character.isalpha() or character in WORD_CHARACTERS:
            current += character
        else:
            if current:
                found.append(current)
            current = ""
    if current:
        found.append(current)
    return [w.strip("-'’") for w in found if any(c.isalpha() for c in w)]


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


def lookup(forms, word):
    """Порядок варіантів той самий, що в `StressDictionary.candidates`."""
    lower = word.lower()
    titled = lower[:1].upper() + lower[1:] if lower else lower
    for candidate in (word, lower, word.capitalize(), titled):
        if candidate in forms:
            return forms[candidate]
    return None


def main():
    if not BENCHMARK.exists():
        sys.exit(f"Немає еталона {BENCHMARK}")
    if not DICTIONARY.exists():
        sys.exit(f"Немає словника {DICTIONARY}. Зробити: Scripts/unpack-stress-dictionary.py")

    forms = load_dictionary(DICTIONARY)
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
        for token in words(sentence):
            word, gold = split_stress(token)
            if syllables(word) < 2 or not gold:
                continue
            counted = True
            lower = word.lower()
            group = "двозначні" if lower in ambiguous else "однозначні"
            tally["усі"] += 1
            tally[group] += 1

            ours = lookup(forms, word)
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
    print(f"  точність серед відповідей  {share(tally['точно'], tally['відповів'])}\n")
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

#!/usr/bin/env python3
"""Розпаковує словник наголосів перед збіркою.

У git лежить стиснутий `uk-stress.bin.xz` (1,8 МБ), у застосунок іде
розпакований `uk-stress.dict` (14 МБ): застосунок читає його прямо з диска,
відображаючи в пам'ять, тож стиснутим він там нікому не потрібен. Тримати в
git обидва означало б додавати по 14 МБ в історію на кожне оновлення словника.

Нічого не робить, якщо розпакований файл уже свіжий.
"""
import lzma
import pathlib
import sys

root = pathlib.Path(__file__).resolve().parent.parent
packed = root / "Sources/Resources/uk-stress.bin.xz"
unpacked = root / "Sources/Resources/uk-stress.bin"

if not packed.exists():
    sys.exit(f"Немає {packed}. Зробити: Scripts/export-stress-dictionary.py")

if unpacked.exists() and unpacked.stat().st_mtime >= packed.stat().st_mtime:
    sys.exit(0)

unpacked.write_bytes(lzma.decompress(packed.read_bytes()))
print(f"Словник наголосів розпаковано: {unpacked.stat().st_size / 1e6:.1f} МБ")

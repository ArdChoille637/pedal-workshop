# SPDX-License-Identifier: MIT
# Shared UI constants for the app core and its screens (pworks/scr_*.py).
from picoware.system.vector import Vector
from picoware.system.colors import TFT_BLACK, TFT_WHITE, TFT_YELLOW
from picoware.system.buttons import BUTTON_CENTER, BUTTON_OK, BUTTON_ENTER

VERSION = "1.0"
SELECT = (BUTTON_CENTER, BUTTON_OK, BUTTON_ENTER)
FG, BG, YELLOW = TFT_WHITE, TFT_BLACK, TFT_YELLOW
F_HINT, F_BODY, F_BIG = 0, 1, 2  # Picoware font sizes 5x8, 7x12, 11x16


def V(x, y):
    return Vector(x, y)

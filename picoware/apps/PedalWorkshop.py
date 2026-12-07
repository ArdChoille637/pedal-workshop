# SPDX-License-Identifier: MIT
# picoware/apps/PedalWorkshop.py - parts, builds and shopping lists for pedal builders.
# Thin entry point. The app itself lives in picoware/apps/pworks/.
_app = None


def start(view_manager) -> bool:
    global _app
    try:
        from pworks.app import App
        _app = App(view_manager)
        _app.draw()
        return True
    except Exception as e:
        print("[PedalWorkshop] start failed:", type(e).__name__, e)
        _app = None
        return False


def run(view_manager) -> None:
    if _app is None:
        view_manager.back()
        return
    _app.tick()


def stop(view_manager) -> None:
    global _app
    from gc import collect
    try:
        if _app is not None:
            _app.flush()
    except Exception as e:
        print("[PedalWorkshop] last save failed:", type(e).__name__, e)
    _app = None
    collect()

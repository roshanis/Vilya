"""The CoreBluetooth stand-in from conftest.py must be active only where the real
framework is missing (Linux). Where the real one exists (macOS), tests must use it."""
import importlib.machinery
import sys


def test_standin_active_only_without_real_corebluetooth():
    import read_connected

    loaded = sys.modules["CoreBluetooth"]
    is_standin = getattr(loaded, "IS_TEST_STANDIN", False)
    # Search sys.path directly, ignoring whatever is already in sys.modules.
    real = importlib.machinery.PathFinder.find_spec("CoreBluetooth")

    if real is None:
        assert is_standin
        assert read_connected.CBUUID is loaded.CBUUID
    else:
        assert not is_standin, "real CoreBluetooth is installed but the test stand-in was used"
        import objc  # pyobjc, installed together with the real CoreBluetooth

        assert isinstance(read_connected.CBUUID, objc.objc_class)

#!/usr/bin/env python3
"""验证进程内 SDK 的错误诊断、身份隔离和销毁；不声称验证了画面互控。"""
import argparse
import ctypes
import json
import os
from pathlib import Path
import tempfile


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("library", type=Path)
    args = parser.parse_args()
    library = ctypes.CDLL(str(args.library.resolve()))
    create = library.hilinka_desktop_create
    create.argtypes, create.restype = [ctypes.c_char_p, ctypes.c_char_p], ctypes.c_void_p
    action = library.hilinka_desktop_action
    action.argtypes, action.restype = [ctypes.c_void_p, ctypes.c_char_p], ctypes.c_void_p
    release = library.hilinka_desktop_free_string
    release.argtypes, release.restype = [ctypes.c_void_p], None
    destroy = library.hilinka_desktop_destroy
    destroy.argtypes, destroy.restype = [ctypes.c_void_p], None
    last_error = library.hilinka_desktop_last_error
    last_error.argtypes, last_error.restype = [], ctypes.c_void_p

    def consume(pointer):
        assert pointer, "SDK did not return a string"
        try:
            return ctypes.string_at(pointer).decode("utf-8")
        finally:
            release(pointer)

    def request(handle, value):
        return json.loads(consume(action(handle, json.dumps(value).encode("utf-8"))))

    assert not create(None, b"HiLinka native regression")
    assert consume(last_error()).strip(), "Initialization error was lost"
    surface = getattr(library, "hilinka_desktop_surface", None)
    if surface is not None:
        surface.argtypes, surface.restype = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_char_p], ctypes.c_void_p
    identities = []
    with tempfile.TemporaryDirectory(prefix="hilinka-native-regression-") as root:
        for account in ("account-a", "account-b", "account-a"):
            directory = str(Path(root) / account)
            handle = create(directory.encode("utf-8"), b"HiLinka native regression")
            assert handle, consume(last_error())
            try:
                result = request(handle, {"action": "identity"})
                assert result["ok"], result
                identity = result["result"]
                assert set(identity) == {"device_id", "device_name", "public_key", "certificate_fingerprint"}
                identities.append(identity)
                status = request(handle, {"action": "status"})
                assert status["ok"] and status["result"]["pid"] == os.getpid()
                assert not status["result"]["host_running"]
                assert not status["result"].get("application_shell_created", False), "Standalone application shell was created in the native SDK"
                if surface is not None:
                    invalid = {"action":"attach","target":"10.0.0.55","session_id":"untrusted","window_id":1,"x":0,"y":0,"width":1,"height":1}
                    assert not json.loads(consume(surface(handle, None, json.dumps(invalid).encode())))["ok"], "Unbound viewer was allowed"
                assert not request(handle, {"action":"close_window","target":"10.0.0.55","session_id":"untrusted","window_id":1})["ok"]
                assert not request(handle, {"action": "unsupported"})["ok"]
                assert not request(handle, {"action": "configure", "profile": {}})["ok"]
                assert not request(handle, {"action": "host", "enabled": True, "port": 39481, "access_code": "test-only-access"})["ok"]
            finally:
                destroy(handle)
    assert identities[0]["device_id"] != identities[1]["device_id"], "Account identities were shared"
    assert identities[0]["device_id"] == identities[2]["device_id"], "Account identity was not retained"
    print(json.dumps({"ok": True, "pid": os.getpid(), "accounts_isolated": True,
                      "identity_retained": True, "initialization_error_visible": True,
                      "unauthorized_host_rejected": True, "desktop_e2e_verified": False}))


if __name__ == "__main__":
    main()

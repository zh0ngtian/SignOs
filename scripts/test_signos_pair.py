import plistlib
import runpy
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

cli = runpy.run_path(str(Path(__file__).with_name("signos-pair")))
PairError = cli["PairError"]


def device(udid, kind="USB"):
    return {"Properties": {"ConnectionType": kind, "SerialNumber": udid}}


class PairTests(unittest.TestCase):
    def test_only_one_usb_device(self):
        wifi = device("other", "Network")
        self.assertEqual(cli["select_device"]([wifi, device("phone")]), "phone")
        for devices in ([], [wifi], [device("phone"), device("pad")]):
            with self.assertRaises(PairError):
                cli["select_device"](devices)

    def test_missing_or_wrong_record(self):
        for record in ({}, {"PairRecordData": plistlib.dumps({"UDID": "other"})}):
            with patch.dict(cli["pair"].__globals__, usbmux=lambda *a, **kw: record):
                with self.assertRaises(PairError):
                    cli["pairing_record"]("phone")

    def test_old_client_times_out_without_sending(self):
        def ctl(group, command, *args):
            self.assertNotEqual((group, command), ("copy", "to"))
            return group == "process"

        with tempfile.TemporaryDirectory() as directory, patch.dict(
            cli["pair"].__globals__, pairing_record=lambda _: b"fixture", devicectl=ctl
        ), patch("time.monotonic", side_effect=[0, 1, 26]), patch("time.sleep"):
            with self.assertRaisesRegex(PairError, "未收到"):
                cli["pair"]("phone", Path(directory))
            self.assertFalse(list(Path(directory).iterdir()))

    def test_handoff(self):
        for responses, outcome in (([b"ready", b"ok"], "ok"), ([b"busy"], "busy"),
                                   ([b"ok"], "premature"), ([b"ready"], "device changed"),
                                   ([b"ready", b"verify"], "verify"), ([b"ready"], "copy failed")):
            with self.subTest(outcome=outcome), tempfile.TemporaryDirectory() as directory:
                folder = Path(directory)
                sent = []

                def mux(message, **fields):
                    if message == "ListDevices":
                        return {"DeviceList": [device("other" if outcome == "device changed" else "phone")]}
                    return {"PairRecordData": plistlib.dumps({"HostPrivateKey": b"fixture"})}

                def ctl(*args):
                    self.assertNotIn("fixture", str(args))
                    if args[:2] == ("copy", "from"):
                        (folder / "status").write_bytes(responses.pop(0))
                    if args[:2] == ("copy", "to"):
                        self.assertTrue(args[-1].startswith("tmp/SignOsMacPairing/"))
                        data = plistlib.loads((folder / "pair").read_bytes())
                        self.assertEqual(data["UDID"], "phone")
                        sent.append(data["HostPrivateKey"])
                        return outcome != "copy failed"
                    return True

                with patch.dict(cli["pair"].__globals__, usbmux=mux, devicectl=ctl):
                    if outcome == "ok":
                        cli["pair"]("phone", folder)
                    else:
                        with self.assertRaises(PairError):
                            cli["pair"]("phone", folder)
                self.assertEqual(sent, [] if outcome in ("busy", "premature", "device changed") else [b"fixture"])
                self.assertFalse((folder / "pair").exists())


if __name__ == "__main__":
    unittest.main()

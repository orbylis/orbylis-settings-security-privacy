# SPDX-FileCopyrightText: 2026 Orbylis Desktop Project
# SPDX-License-Identifier: GPL-3.0-or-later
"""orbylis-startup against a folder in place of /boot and a fake runner. What GRUB makes of the files was checked in a
virtual machine; these tests hold the files to that shape."""
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import sys
import tempfile
import unittest

HELPER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "helper", "orbylis-startup")
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("startup", HELPER)
startup = importlib.util.module_from_spec(importlib.util.spec_from_loader("startup", loader))
loader.exec_module(startup)

CMDLINE = "root=UUID=1 rw rd.luks.name=abcd-1=orbylis-root\n"
CHIP = {"type": "systemd-tpm2", "keyslots": ["1"]}


class Runner:
    def __init__(self, tokens=()):
        self.calls, self.tokens, self.fail = [], dict(enumerate(tokens)), None

    def __call__(self, argv, stdin=None, env=None):
        self.calls.append((argv, stdin, env))
        if self.fail == argv[0]:
            raise startup.Refused("%s failed" % argv[0])
        if argv[0] == "findmnt":
            return "/dev/mapper/orbylis-root\n"
        if argv[0] == "cryptsetup":
            return json.dumps({"tokens": self.tokens})
        if argv[0] == "systemd-cryptenroll":
            pin = [a for a in argv if a.startswith("--tpm2-with-pin=")]
            self.tokens = {0: dict(CHIP, **{"tpm2-pin": pin == ["--tpm2-with-pin=yes"]})} if pin else {}
        return ""

    def ran(self, program):
        return [call for call in self.calls if call[0][0] == program]


class StartupTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        root = self.temporary.name
        self.boot = os.path.join(root, "boot")
        os.makedirs(self.boot + "/grub2")
        self.put("grub2/grub.cfg", "source ${prefix}/user.cfg\nblscfg\n")
        secure = os.path.join(root, "secureboot")
        with open(secure, "wb") as handle:
            handle.write(b"\x06\x00\x00\x00\x01")
        cmdline = os.path.join(root, "cmdline")
        with open(cmdline, "w") as handle:
            handle.write(CMDLINE)
        tpm = os.path.join(root, "tpm")
        open(tpm, "w").close()
        self.runner = Runner([CHIP])
        self.machine = startup.Machine(self.runner, self.boot, cmdline, os.path.join(root, "state"), tpm, secure)

    def put(self, name, text):
        with open(os.path.join(self.boot, name), "w") as handle:
            handle.write(text)

    def get(self, name):
        return startup.read(os.path.join(self.boot, name))

    def hash_of(self, user):
        line = [l for l in self.get("grub2/user.cfg").split("\n") if l.startswith("password_pbkdf2 %s " % user)]
        return line[0].split()[2] if line else None

    def matches(self, user, password):
        _, _, _, rounds, salt, digest = self.hash_of(user).split(".")
        made = hashlib.pbkdf2_hmac("sha512", password.encode(), bytes.fromhex(salt), int(rounds), 64)
        return made == bytes.fromhex(digest)

    def test_nothing_set_asks_nothing(self):
        state = self.machine.status()
        self.assertEqual((state["require"], state["menu_password"], state["supported"]), ("nothing", False, True))
        self.assertIsNone(self.get("grub2/user.cfg"))

    def test_boot_password_is_asked_by_a_menu_that_is_never_left(self):
        state = self.machine.require("password", "secret word", "")
        self.assertEqual(state["require"], "password")
        config = self.get("grub2/user.cfg")
        self.assertIn('set superusers="boot"', config)
        self.assertIn("while true; do\n    configfile $prefix/orbylis-start.cfg", config)
        self.assertIn("--users boot", self.get("grub2/orbylis-start.cfg"))
        self.assertTrue(self.matches("boot", "secret word"))
        self.assertNotIn("secret word", config)
        self.assertEqual(os.stat(self.boot + "/grub2/user.cfg").st_mode & 0o777, 0o600)

    def test_menu_password_alone_leaves_starting_free(self):
        state = self.machine.menu_password("on", "only admins")
        self.assertEqual((state["require"], state["menu_password"]), ("nothing", True))
        self.assertIn('set superusers="admin"', self.get("grub2/user.cfg"))
        self.assertNotIn("configfile", self.get("grub2/user.cfg"))
        self.assertIsNone(self.get("grub2/orbylis-start.cfg"))

    def test_each_password_is_kept_when_the_other_changes(self):
        self.machine.require("password", "for starting", "")
        self.machine.menu_password("on", "for editing")
        self.assertTrue(self.matches("boot", "for starting") and self.matches("admin", "for editing"))
        self.machine.require("nothing", "", "")
        self.assertTrue(self.matches("admin", "for editing"))
        self.machine.menu_password("off", "")
        self.assertIsNone(self.get("grub2/user.cfg"))
        self.assertIsNone(self.get("grub2/orbylis-start.cfg"))

    def test_other_systems_follow_the_boot_password(self):
        self.put("grub2/custom.cfg", startup.INSTALLER_MENU + "\nmenuentry 'Windows' {\n}\n")
        self.machine.require("password", "secret word", "")
        self.assertIn("menuentry 'Windows' $orbylis_access {", self.get("grub2/custom.cfg"))

    def test_passwords_set_up_by_hand_are_left_alone(self):
        self.put("grub2/user.cfg", "GRUB2_PASSWORD=grub.pbkdf2.sha512.1.a.b\n")
        self.assertEqual(self.machine.status()["require"], "custom")
        with self.assertRaises(startup.Refused):
            self.machine.require("password", "secret word", "")
        self.assertTrue(self.get("grub2/user.cfg").startswith("GRUB2_PASSWORD"))

    def test_passwords_the_boot_loader_cannot_read_are_refused(self):
        for password in ("abc", "pässword", "tab\there"):
            with self.assertRaises(startup.Refused):
                self.machine.require("password", password, "")

    def test_pin_takes_the_place_of_the_boot_password(self):
        self.machine.require("password", "for starting", "")
        state = self.machine.require("pin", "2468", "recovery words")
        self.assertEqual(state["require"], "pin")
        argv, stdin, env = self.runner.ran("systemd-cryptenroll")[-1]
        self.assertIn("--tpm2-with-pin=yes", argv)
        self.assertEqual((stdin, env), ("recovery words", {"NEWPIN": "2468"}))
        self.assertFalse(any("2468" in word or "recovery" in word for call in self.runner.calls for word in call[0]))
        self.assertIsNone(self.get("grub2/user.cfg"))

    def test_a_refused_key_changes_nothing(self):
        self.machine.require("password", "for starting", "")
        self.runner.fail = "systemd-cryptenroll"
        with self.assertRaises(startup.Refused):
            self.machine.require("pin", "2468", "wrong")
        self.assertTrue(self.matches("boot", "for starting"))

    def test_without_the_pin_the_chip_unlocks_as_before(self):
        self.machine.require("pin", "2468", "key")
        self.assertEqual(self.machine.require("nothing", "", "key")["require"], "nothing")
        self.assertIn("--tpm2-with-pin=no", self.runner.ran("systemd-cryptenroll")[-1][0])

    def test_a_drive_that_asked_for_its_password_does_so_again(self):
        self.runner.tokens = {}
        self.machine.require("pin", "2468", "passphrase")
        self.assertIn("--append-if-missing=rd.luks.options=abcd-1=tpm2-device=auto", self.runner.ran("rpm-ostree")[0][0])
        self.machine.require("nothing", "", "")
        self.assertEqual(self.runner.ran("systemd-cryptenroll")[-1][0],
                         ["systemd-cryptenroll", "--wipe-slot=tpm2", "/dev/disk/by-uuid/abcd-1"])
        self.assertIn("--delete-if-present=rd.luks.options=abcd-1=tpm2-device=auto", self.runner.ran("rpm-ostree")[-1][0])

    def test_installer_writes_into_the_new_system(self):
        startup.install(self.boot, "for starting", "", self.runner)
        self.assertTrue(self.matches("boot", "for starting"))
        self.assertTrue(self.runner.ran("setfattr"))
        self.assertFalse(self.runner.ran("mount"))

    def test_read_only_boot_is_writable_only_while_written(self):
        startup.write_boot(self.boot, None, startup.pbkdf2("pass"), self.runner, read_only=True)
        self.assertEqual([call[0][2] for call in self.runner.ran("mount")], ["remount,rw", "remount,ro"])


if __name__ == "__main__":
    unittest.main()

/*
 * SPDX-License-Identifier: LGPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

/**
 * Orbylis Desktop: what the computer asks for when it starts, on the Locking page. orbylis-startup, run as root,
 * writes the boot loader's passwords and enrolls the security chip PIN; secrets go on its standard input only.
 * Downstream only; remove if upstream gains an equivalent.
 */
public class SecurityPrivacy.StartupSection : Gtk.Box {
    private const string HELPER = "/usr/libexec/orbylis-startup";
    private const int MINIMUM_LENGTH = 4;

    internal Adw.ComboRow require_row;
    internal Adw.SwitchRow menu_row;
    private Gtk.Label error_label;
    private string[] choices = {};
    private string current = "nothing";
    private bool loading = true;

    construct {
        orientation = VERTICAL;
        spacing = 6;
        margin_top = 18;
        visible = false;

        require_row = new Adw.ComboRow () {
            title = _("Require to start")
        };
        menu_row = new Adw.SwitchRow () {
            title = _("Boot menu password"),
            subtitle = _("Needed to change how the computer starts from the boot menu. Enter the name “admin” there")
        };

        var list = new Gtk.ListBox () {
            selection_mode = NONE
        };
        list.add_css_class ("boxed-list");
        list.append (require_row);
        list.append (menu_row);

        error_label = new Gtk.Label ("") {
            wrap = true,
            xalign = 0,
            visible = false
        };
        error_label.add_css_class (Granite.CssClass.ERROR);

        var note = new Gtk.Label (_("With a boot password or PIN, the computer does not come back by itself after a restart, so it can't be reached remotely until someone types it. Boot passwords can be removed by someone who starts the computer from a USB stick; only a security chip PIN protects the drive against that.")) {
            wrap = true,
            xalign = 0
        };
        note.add_css_class (Granite.CssClass.DIM);
        note.add_css_class (Granite.CssClass.SMALL);

        append (new Granite.HeaderLabel (_("Starting the computer")));
        append (list);
        append (error_label);
        append (note);

        require_row.notify["selected"].connect (() => {
            if (!loading) {
                change_require.begin (choices[require_row.selected]);
            }
        });
        menu_row.notify["active"].connect (() => {
            if (!loading) {
                change_menu.begin (menu_row.active);
            }
        });
        refresh.begin ();
    }

    private async string run_helper (string[] arguments, string input) throws Error {
        string[] argv = { "pkexec", HELPER };
        foreach (unowned var argument in arguments) {
            argv += argument;
        }

        var process = new Subprocess.newv (argv, STDIN_PIPE | STDOUT_PIPE | STDERR_PIPE);
        string? output;
        string? errors;
        yield process.communicate_utf8_async (input, null, out output, out errors);
        if (process.get_if_exited () && process.get_exit_status () == 126) {
            throw new IOError.CANCELLED ("");
        }

        if (!process.get_successful ()) {
            throw new IOError.FAILED ((errors ?? "").strip ());
        }

        return output ?? "";
    }

    private void show_state (Json.Object state) {
        current = state.get_string_member ("require");
        var pin_offered = state.get_boolean_member ("pin_available") || current == "pin";

        string[] ids = { "nothing", "password" };
        string[] names = { _("Nothing"), _("Boot password") };
        if (pin_offered) {
            ids += "pin";
            names += _("Security chip PIN");
        }

        loading = true;
        choices = ids;
        require_row.model = new Gtk.StringList (names);
        for (uint i = 0; i < ids.length; i++) {
            if (ids[i] == current) {
                require_row.selected = i;
            }
        }

        switch (current) {
            case "password":
                require_row.subtitle = _("Asked before anything starts. Enter the name “boot” there");
                break;
            case "pin":
                require_row.subtitle = _("The security chip unlocks the drive only with the PIN");
                break;
            case "custom":
                require_row.subtitle = _("The boot loader's passwords were set up by hand");
                break;
            default:
                require_row.subtitle = "";
                break;
        }

        menu_row.active = state.get_boolean_member ("menu_password");
        var editable = state.get_boolean_member ("supported");
        require_row.sensitive = editable;
        menu_row.sensitive = editable;
        loading = false;
        visible = editable || current == "custom";
    }

    private async void refresh () {
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (yield run_helper ({ "status" }, ""));
            var state = parser.get_root ().get_object ();
            if (!state.has_member ("require")) {
                throw new IOError.INVALID_DATA ("Not an answer about starting");
            }

            show_state (state);
        } catch (Error e) {
            debug ("What is asked at startup can't be shown: %s", e.message);
            visible = false;
        }
    }

    private async void apply (string[] arguments, string input) {
        require_row.sensitive = false;
        menu_row.sensitive = false;
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (yield run_helper (arguments, input));
            error_label.visible = false;
            show_state (parser.get_root ().get_object ());
        } catch (Error e) {
            if (!(e is IOError.CANCELLED)) {
                error_label.label = e.message;
                error_label.visible = true;
            }

            yield refresh ();
        }
    }

    private async void change_require (string choice) {
        if (choice == current) {
            return;
        }

        string secret = "";
        string key = "";
        if (choice != "nothing" || current == "pin") {
            var title = choice == "pin" ? _("Set a security chip PIN") :
                (choice == "password" ? _("Set a boot password") : _("Stop asking for the PIN"));
            var description = choice == "pin"
                ? _("The PIN is asked each time the computer starts. After too many wrong tries the security chip makes you wait.")
                : (choice == "password"
                    ? _("It is asked before anything starts, with the name “boot”. The boot loader reads the keyboard as US English.")
                    : _("The drive will unlock as it did before the PIN."));
            if (!yield ask (title, description,
                            choice == "nothing" ? null : (choice == "pin" ? _("PIN") : _("Boot password")),
                            current == "pin" || choice == "pin", out secret, out key)) {
                yield refresh ();
                return;
            }
        }

        yield apply ({ "require", choice }, "%s\n%s\n".printf (secret, key));
    }

    private async void change_menu (bool enable) {
        string secret = "";
        string key;
        if (enable) {
            if (!yield ask (_("Set a boot menu password"),
                            _("It is needed, with the name “admin”, to edit boot entries, use the boot loader's command line or open the firmware settings from the boot menu. The boot loader reads the keyboard as US English."),
                            _("Boot menu password"), false, out secret, out key)) {
                yield refresh ();
                return;
            }
        }

        yield apply ({ "menu-password", enable ? "on" : "off" }, secret + "\n");
    }

    /* Asks for a new password or PIN, typed twice, and for a key to the drive when it has to be unlocked */
    private async bool ask (string title, string description, string? secret_label, bool wants_key,
                            out string secret, out string key) {
        var dialog = new Granite.MessageDialog (title, description, new ThemedIcon ("system-lock-screen"),
                                                Gtk.ButtonsType.CANCEL) {
            transient_for = (Gtk.Window) get_root (),
            modal = true
        };
        var accept = (Gtk.Button) dialog.add_button (_("Apply"), Gtk.ResponseType.ACCEPT);
        accept.add_css_class ("suggested-action");
        dialog.custom_bin.orientation = VERTICAL;
        dialog.custom_bin.spacing = 6;

        var entry = new Gtk.PasswordEntry () { show_peek_icon = true, activates_default = true };
        var again = new Gtk.PasswordEntry () { activates_default = true };
        var key_entry = new Gtk.PasswordEntry () { show_peek_icon = true, activates_default = true };
        if (secret_label != null) {
            dialog.custom_bin.append (new Granite.HeaderLabel (secret_label) { mnemonic_widget = entry });
            dialog.custom_bin.append (entry);
            dialog.custom_bin.append (new Granite.HeaderLabel (_("Type it again")) { mnemonic_widget = again });
            dialog.custom_bin.append (again);
        }

        if (wants_key) {
            dialog.custom_bin.append (new Granite.HeaderLabel (_("Recovery key or encryption password")) {
                mnemonic_widget = key_entry
            });
            dialog.custom_bin.append (key_entry);
        }

        // Turning the PIN off needs no key on a drive that asked for its password before
        var needs_key = wants_key && secret_label != null;
        accept.sensitive = secret_label == null;
        Callback check = () => {
            accept.sensitive = (secret_label == null
                    || (entry.text.char_count () >= MINIMUM_LENGTH && entry.text == again.text))
                && (!needs_key || key_entry.text != "");
        };
        entry.changed.connect (() => check ());
        again.changed.connect (() => check ());
        key_entry.changed.connect (() => check ());

        var response = Gtk.ResponseType.NONE;
        dialog.response.connect ((id) => {
            response = (Gtk.ResponseType) id;
            Idle.add (ask.callback);
        });
        dialog.present ();
        yield;

        var accepted = response == Gtk.ResponseType.ACCEPT;
        secret = entry.text;
        key = key_entry.text;
        dialog.destroy ();
        return accepted;
    }

    private delegate void Callback ();
}

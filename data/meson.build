i18n.merge_file(
    input: 'security-privacy.metainfo.xml.in',
    output: gettext_name + '.metainfo.xml',
    po_dir: meson.project_source_root() / 'po' / 'extra',
    type: 'xml',
    install: true,
    install_dir: datadir / 'metainfo'
)

install_data(
    'security-privacy.gschema.xml',
    rename: gettext_name + '.gschema.xml',
    install_dir: datadir / 'glib-2.0' / 'schemas'
)

i18n.merge_file(
    input: 'org.orbylis.gameprotection.policy.in',
    output: 'org.orbylis.gameprotection.policy',
    po_dir: meson.project_source_root() / 'po',
    install: true,
    install_dir: datadir / 'polkit-1' / 'actions'
)

install_data('../helper/orbylis-game-protection', install_dir: prefix / get_option('libexecdir'), install_mode: 'rwxr-xr-x')

i18n.merge_file(
    input: 'org.orbylis.startup.policy.in',
    output: 'org.orbylis.startup.policy',
    po_dir: meson.project_source_root() / 'po',
    install: true,
    install_dir: datadir / 'polkit-1' / 'actions'
)

install_data('../helper/orbylis-startup', install_dir: prefix / get_option('libexecdir'), install_mode: 'rwxr-xr-x')

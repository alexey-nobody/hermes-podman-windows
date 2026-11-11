"""Build-time configuration; no runtime entrypoint or changes to Hermes sources."""
import importlib.metadata
import pathlib
import subprocess
import sys
import sysconfig

assert sys.version_info[:2] == (3, 13), "Review persistent package ABI before changing Python"
root = pathlib.Path('/opt/hermes-runtime')
root.mkdir(exist_ok=True)
target = '/opt/data/.local/python/hermes-f97608f1-cp313'
(root / 'uv.toml').write_text(f'[pip]\ntarget = "{target}"\nlink-mode = "copy"\n')
# Protect the runtime's bundled dependencies from incompatible optional installs.
pins = sorted({f"{d.metadata['Name']}=={d.version}" for d in importlib.metadata.distributions()
               if d.metadata.get('Name') and d.metadata['Name'].lower() != 'hermes-agent'})
(root / 'base-constraints.txt').write_text('\n'.join(pins) + '\n')
# Process .pth files as well as ordinary packages. Bundled packages take precedence.
webui_site = subprocess.check_output([
    '/opt/hermes-webui/venv/bin/python', '-c',
    "import sys,sysconfig; assert sys.version_info[:2] == (3,13); print(sysconfig.get_paths()['purelib'])"
], text=True).strip()
for directory in (sysconfig.get_paths()['purelib'], webui_site):
    site = pathlib.Path(directory)
    assert site.is_dir(), f'Missing runtime site-packages: {site}'
    (site / 'hermes_persistent_packages.pth').write_text(
        f'import os, pathlib, site; os.getuid() != 0 and pathlib.Path({target!r}).mkdir(parents=True, exist_ok=True); site.addsitedir({target!r})\n')

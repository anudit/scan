#!/usr/bin/env python3
"""Relink pinned DuckDB archives with a matching, reduced extension loader.

Usage: scripts/build-tailored-duckdb.py /path/to/duckdb-2.0.1 --version 2.0.1
Outputs experimental libraries under .build/duckdb-tailored; leaves Vendor and dist unchanged.
Requires the matching source and the archives fetched by scripts/bootstrap.sh.
The Parquet extension is compiled from source with scripts/patches applied, so deep row
seeks skip whole pages instead of decoding them. The Excel extension is fetched by DuckDB's
build at the commit pinned in its .github/config/extensions/excel.cmake and compiled from source.
"""
import argparse
import pathlib
import shutil
import subprocess
import sys

root = pathlib.Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('source', type=pathlib.Path)
parser.add_argument('--version', required=True, help='DuckDB version of the source and the archives, such as 2.0.1')
parser.add_argument('--patches', type=pathlib.Path, default=root / 'scripts/patches', help='folder of duckdb-*.patch files to apply to the source')
parser.add_argument('--minizip', type=pathlib.Path, help='minizip-ng install prefix, needed for Excel')
parser.add_argument('--variant', choices=['no-autocomplete', 'lean', 'all'], default='all')
args = parser.parse_args()
if args.variant in ['all', 'no-autocomplete'] and not args.minizip:
    parser.error('--minizip is required to build the Excel extension')
source = args.source.resolve()
vendor = root / 'Vendor/DuckDB'
for patch in sorted(args.patches.resolve().glob('duckdb-*.patch')) if args.patches.is_dir() else []:
    # Apply once; a clean reverse dry run means the source already carries the patch.
    applied = subprocess.run(['patch', '-p1', '-R', '--dry-run', '-s', '-f', '-i', str(patch)],
                             cwd=source, capture_output=True).returncode == 0
    if not applied:
        subprocess.run(['patch', '-p1', '-s', '-f', '-i', str(patch)], cwd=source, check=True)
for variant, extensions in [('no-autocomplete', ['json', 'icu', 'core_functions', 'parquet', 'excel']),
                            ('lean', ['json', 'core_functions', 'parquet'])]:
    if args.variant not in ['all', variant]:
        continue
    folder = root / '.build/duckdb-tailored' / variant
    # A folder configured for another DuckDB version's source cannot be reused.
    cache = folder / 'CMakeCache.txt'
    if cache.exists() and f'CMAKE_HOME_DIRECTORY:INTERNAL={source}\n' not in cache.read_text():
        shutil.rmtree(folder)
    subprocess.run(['cmake', '-S', str(source), '-B', str(folder), '-G', 'Ninja',
                    '-DCMAKE_BUILD_TYPE=Release', '-DCMAKE_OSX_DEPLOYMENT_TARGET=14.0',
                    '-DBUILD_EXTENSIONS=' + ';'.join(extensions), '-DBUILD_UNITTESTS=OFF',
                    '-DBUILD_SHELL=OFF', '-DOVERRIDE_GIT_DESCRIBE=v' + args.version]
                   # vcpkg puts its include root on the path; the extension includes "minizip-ng/mz.h".
                   + ([f'-DCMAKE_PREFIX_PATH={args.minizip.resolve()}', f'-DCMAKE_CXX_FLAGS=-I{args.minizip.resolve()}/include']
                      if 'excel' in extensions else []), check=True)
    subprocess.run(['cmake', '--build', str(folder), '--target', 'parquet_extension']
                   + (['excel_extension'] if 'excel' in extensions else []) + ['-j', '8'], check=True)
    # DuckDB 2.0 registers statically linked extensions through a generated function, which a small object
    # calls before main. The optional httplib and loadable_extensions capabilities are left out, as before.
    loader = folder / 'static_extension_loader'
    subprocess.run([sys.executable, str(source / 'scripts/generate_static_extension_loader.py'), '-o', f'{loader}.c', *extensions], check=True)
    flags = ['-c', '-O2', '-fPIC', '-mmacosx-version-min=14.0', f'-I{source}/src/include']
    subprocess.run(['clang', *flags, f'{loader}.c', '-o', f'{loader}.o'], check=True)
    subprocess.run(['clang++', '-std=c++17', *flags, str(source / 'extension/loader/static_extension_autoregister.cpp'),
                    '-o', str(folder / 'static_extension_autoregister.o')], check=True)
    output = folder / 'libduckdb_shared.dylib'
    cmd = ['clang++', '-dynamiclib', '-mmacosx-version-min=14.0', '-O2', '-Wl,-dead_strip',
           f'{loader}.o', str(folder / 'static_extension_autoregister.o'),
           f'-Wl,-force_load,{vendor}/libduckdb_static.a']
    # Parquet and Excel are built from source above; the rest come from the release archives.
    cmd += [f'-Wl,-force_load,{folder}/extension/{ext}/lib{ext}_extension.a' if ext in ['parquet', 'excel']
            else f'-Wl,-force_load,{vendor}/lib{ext}_extension.a' for ext in extensions]
    if 'excel' in extensions:
        # Expat and zlib are system libraries; minizip-ng is linked statically.
        cmd += [str(args.minizip.resolve() / 'lib/libminizip-ng.a'), '-lexpat', '-lz']
    cmd += ['-Wl,-install_name,@rpath/libduckdb_shared.dylib', '-o', str(output)]
    subprocess.run(cmd, check=True)
    subprocess.run(['xcrun', 'strip', '-x', str(output)], check=True)
    print(f'{variant}: {output.stat().st_size / 1024**2:.2f} MiB', flush=True)

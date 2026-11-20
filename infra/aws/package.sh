#!/usr/bin/env bash
set -euo pipefail

# Builds the Lambda deployment zip: dependencies + handler code flat at the zip
# root ("Jeden zip" packaging - code + deps together, no Lambda Layer).
cd "$(dirname "$0")"

rm -rf build/package build/ingest_lambda.zip
mkdir -p build/package

uv pip install --no-cache --target build/package -r lambda/requirements.txt
cp lambda/lambda_handler.py build/package/

# `zip` binary isn't available in this environment - zipfile is stdlib, no new dependency.
python3 -c "
import pathlib, zipfile
root = pathlib.Path('build/package')
with zipfile.ZipFile('build/ingest_lambda.zip', 'w', zipfile.ZIP_DEFLATED) as zf:
    for path in root.rglob('*'):
        if path.is_file() and '__pycache__' not in path.parts:
            zf.write(path, path.relative_to(root))
"

echo "Built: $(pwd)/build/ingest_lambda.zip"

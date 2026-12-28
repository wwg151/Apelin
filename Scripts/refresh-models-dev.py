#!/usr/bin/env python3
"""Build Apelin's offline catalog in the Luros models.dev snapshot format."""
import argparse
import json
import math
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

SOURCE = 'https://models.dev/api.json'
TARGET = 'Apelin/Resources/models.dev.json'


def decimal(value):
    if isinstance(value, bool):
        return None
    try:
        result = float(value)
    except (TypeError, ValueError, OverflowError):
        return None
    return result if math.isfinite(result) and result >= 0 else None


def tokens(value):
    n = decimal(value)
    return int(n) if n is not None and 1 <= n < 2**63 else None


def strings(value):
    return [s for s in value if isinstance(s, str) and s] if isinstance(value, list) else []


def entry(raw):
    limit = raw.get('limit') if isinstance(raw.get('limit'), dict) else {}
    modes = raw.get('modalities') if isinstance(raw.get('modalities'), dict) else {}
    prices = raw.get('cost') if isinstance(raw.get('cost'), dict) else {}
    cost = {}
    for key, name in [('input', 'input'), ('output', 'output'), ('cache_read', 'cacheRead'), ('cache_write', 'cacheWrite')]:
        if (price := decimal(prices.get(key))) is not None:
            cost[name] = price
    options = raw.get('reasoning_options')
    efforts = []
    for option in options if isinstance(options, list) else []:
        if isinstance(option, dict) and option.get('type') == 'effort':
            efforts = [s.lower() for s in strings(option.get('values'))]
            if efforts:
                break
    fields = {
        'name': raw.get('name') if isinstance(raw.get('name'), str) else None,
        'context': tokens(limit.get('context', raw.get('context', raw.get('context_window')))),
        'output': tokens(limit.get('output', raw.get('output', raw.get('max_tokens')))),
        'input': strings(modes.get('input', raw.get('input'))) or None,
        'reasoning': raw.get('reasoning') if isinstance(raw.get('reasoning'), bool) else None,
        'efforts': efforts or None,
        'cost': cost or None,
    }
    return {k: v for k, v in fields.items() if v is not None}


def trim(catalog):
    models = {}
    for provider, data in catalog.items():
        if not provider or not isinstance(data, dict) or not isinstance(data.get('models'), dict):
            continue
        rows = {}
        for key, raw in data['models'].items():
            if not key or not isinstance(raw, dict):
                continue
            row = entry(raw)
            # The app's snapshot requires at least one capability field; a row
            # that carries only a display name would invalidate the whole file.
            if row and any(field in row for field in ('context', 'output', 'input', 'reasoning')):
                rows[key] = row
        if rows:
            models[provider] = rows
    if not models:
        raise ValueError('No usable models in response')
    return models


def refresh(target, source):
    request = urllib.request.Request(source, headers={'Accept': 'application/json', 'User-Agent': 'ApelinModelCatalog/1.0'})
    with urllib.request.urlopen(request, timeout=120) as response:
        if response.status not in (None, 200):
            raise ValueError(f'Unexpected status: {response.status}')
        models = trim(json.load(response))
    count = sum(map(len, models.values()))
    if target.is_file():
        try:
            old = json.loads(target.read_text(encoding='utf-8'))
            if old.get('models') == models and old.get('generatedAt'):
                print(f'Unchanged: {count} models')
                return
        except (ValueError, AttributeError):
            pass
    stamp = datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    snapshot = {'generatedAt': stamp, 'source': source, 'models': models}
    text = json.dumps(snapshot, sort_keys=True, separators=(',', ':'), ensure_ascii=False, allow_nan=False) + '\n'
    if len(text.encode()) > 16 * 1024 * 1024:
        raise ValueError('Snapshot exceeds the app size limit')
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(text, encoding='utf-8')
    print(f'Updated: {len(models)} providers, {count} models, {stamp}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root', nargs='?', type=Path, default=Path('.'))
    parser.add_argument('--source', default=SOURCE)
    args = parser.parse_args()
    refresh(args.root / TARGET, args.source)

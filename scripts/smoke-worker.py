#!/usr/bin/env python3
"""Bounded low-load integration checks. Never starts the full-load UI mode."""
import json
import subprocess
import time
from pathlib import Path

binary = Path(__file__).resolve().parents[1] / 'dist/WarmUp.app/Contents/MacOS/WarmUp'

def launch(cpu=0, gpu=0, lifetime=20):
    p = subprocess.Popen([str(binary), '--worker'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    p.stdin.write(json.dumps(dict(cpu=cpu, gpu=gpu, reduced=True, lifetime=lifetime)) + '\n')
    p.stdin.flush()
    return p

p = launch(cpu=0.02, gpu=0.05, lifetime=3)
try:
    p.wait(timeout=7)
    reports = [json.loads(line) for line in p.stdout if line.strip()]
    assert p.returncode == 0 and reports, 'Worker did not finish by its deadline'
    assert all(not r.get('error') for r in reports), reports
    assert any(r['batches'] > 0 for r in reports), 'No CPU computation'
    assert any(r['gpuAvailable'] and r['gpuBusy'] > 0 for r in reports), 'No Metal computation'
    print('PASS: low-load CPU + GPU, report telemetry, independent deadline')
finally:
    if p.poll() is None: p.kill()

p = launch()
try:
    time.sleep(0.2)
    start = time.monotonic()
    p.stdin.close()
    p.wait(timeout=2)
    assert p.returncode == 0
    print(f'PASS: control-pipe EOF stopped worker in {time.monotonic() - start:.3f}s')
finally:
    if p.poll() is None: p.kill()

p = launch()
try:
    p.wait(timeout=9)
    assert p.returncode == 0
    print('PASS: missing heartbeat stops worker while control pipe stays open')
finally:
    if p.poll() is None: p.kill()

# Slider endpoint integration: a live worker must stop dispatching at 0%.
p = launch(cpu=0.02, gpu=0.05, lifetime=8)
try:
    time.sleep(2)
    p.stdin.write(json.dumps(dict(cpu=0, gpu=0, reduced=True, lifetime=5)) + '\n')
    p.stdin.flush()
    time.sleep(3)
    p.stdin.close()
    p.wait(timeout=2)
    reports = [json.loads(line) for line in p.stdout if line.strip()]
    assert len(reports) >= 4, reports
    assert reports[-1]['batches'] == reports[-2]['batches'], 'CPU kept computing at zero'
    assert reports[-1]['gpuBusy'] == 0, 'GPU kept dispatching at zero'
    print('PASS: changing a running worker to 0% stops CPU and GPU computation')
finally:
    if p.poll() is None: p.kill()

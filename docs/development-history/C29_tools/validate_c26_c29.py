#!/usr/bin/env python3
"""Focused structural validation for C26-C29; does not run project-wide tests."""
from pathlib import Path
import hashlib, json, sys
root = Path(__file__).resolve().parents[1] / 'nasiyah_workspaces/c12-zip-reader/source'
required = [
 'android_app/lib/methods/method_skill_bridge.dart',
 'android_app/lib/methods/method_discovery.dart',
 'android_app/lib/neural/neural_architecture.dart',
 'android_app/lib/neural/tokenizer.dart',
 'android_app/test/methods/method_skill_bridge_test.dart',
 'android_app/test/methods/method_discovery_test.dart',
 'android_app/test/neural/neural_architecture_test.dart',
 'android_app/test/neural/tokenizer_test.dart',
]
checks=[]
for rel in required:
 p=root/rel
 checks.append({'check':f'exists:{rel}','passed':p.is_file(),'sha256':hashlib.sha256(p.read_bytes()).hexdigest() if p.is_file() else None})
bridge=(root/required[0]).read_text()
discovery=(root/required[1]).read_text()
architecture=(root/required[2]).read_text()
tokenizer=(root/required[3]).read_text()
methods=(root/'android_app/lib/methods/methods.dart').read_text()
checks += [
 {'check':'C26 references C25 evaluation result','passed':'MethodEvaluationResult' in bridge},
 {'check':'C27 is catalog based and non-installing','passed':'directory.catalog' in discovery and 'MethodEntry.fromSuggestion' in discovery and 'MethodEntry.fromSuggestion' in discovery and 'GenUI.' not in discovery},
 {'check':'C28 initializes weights locally and trains','passed':'_weights' in architecture and 'trainSample' in architecture and 'Glorot/Xavier' in architecture},
 {'check':'C28 connects C29 tokenizer','passed':"import 'tokenizer.dart'" in architecture and 'forwardText' in architecture},
 {'check':'C29 Unicode tokenization and special tokens','passed':r'\p{L}' in tokenizer and all(x in tokenizer for x in ['<pad>','<unk>','<bos>','<eos>'])},
 {'check':'C26/C27 exports preserved','passed':"export 'method_skill_bridge.dart';" in methods and "export 'method_discovery.dart';" in methods},
 {'check':'no C30 implementation created','passed':not (root/'android_app/lib/neural/neural_training_pipeline.dart').exists()},
]
report={'checks':checks,'passed':sum(c['passed'] for c in checks),'failed':sum(not c['passed'] for c in checks),'dart_flutter_tests':'NOT RUN: Dart/Flutter SDK unavailable'}
out=Path(__file__).resolve().parents[1]/'C29_VALIDATION.json'
out.write_text(json.dumps(report,ensure_ascii=False,indent=2)+'\n')
print(json.dumps(report,ensure_ascii=False,indent=2))
sys.exit(0 if report['failed']==0 else 1)

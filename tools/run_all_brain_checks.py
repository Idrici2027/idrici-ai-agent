#!/usr/bin/env python3
"""Runs every SQL-level Brain verification tool and prints a summary.

IMPORTANT: this exercises the SQL and a transcription of the repository flow
against real SQLite. It does NOT compile or run the Dart code. Real validation
needs: cd android_app && flutter pub get && flutter analyze && flutter test
"""
import subprocess, sys, pathlib

TOOLS = [
    "check_brain_schema.py", "check_memories_repository.py",
    "check_knowledge_repository.py", "check_experiences_repository.py",
    "check_skills_repository.py", "check_skill_links.py",
    "check_brain_integration.py", "check_brain_storage.py",
    "check_saf_dart.py", "check_saf_native.py", "check_backup_engine.py",
    "check_backup_validator.py", "check_backup_staging.py",
    "check_staged_verifier.py", "check_staged_relationships.py",
    "check_staging_workflow.py", "check_restore_preflight_snapshot.py",
    "check_restore_transaction.py", "check_activation_journal.py",
    "check_activation_journal_store.py", "check_activation_readiness.py",
    "check_preflight_foundation.py", "check_preflight_readiness.py",
    "check_migration_manifest_validation.py", "check_migration_integrity.py",
    "check_extraction_conflicts.py", "check_experience_learning.py",
    "check_skills_engine.py", "check_brain_disable.py", "check_brain_purge.py",
    "check_panel_memories.py", "check_panel_experiences.py",
    "check_panel_skills.py", "check_conversation_learning.py", "check_local_learning_c4.py", "check_local_conversation_c5.py", "check_deferred_learning_c5a.py", "check_pending_messages_c5b1.py", "check_restore_local_messages_c5b2.py", "check_sync_c5b3.py", "check_deferred_sync_c5b4.py", "check_consent_scope_c5b5.py",
    "check_install_location_c6.py",
    "check_native_libs_sd_c7.py",
    "check_nasiyah_zip_analysis.py",
    "check_nasiyah_gap_evolution.py",
    "check_nasiyah_update_c58.py",
    "check_conversation_retrieval.py", "check_brain_identity.py",
    "check_deletion_foundation.py", "check_brain_backup_foundation.py",
    "check_brain_restore_foundation.py", "check_direct_staging_deletion.py",
]
here = pathlib.Path(__file__).parent
failed = 0
total = 0
for t in TOOLS:
    r = subprocess.run([sys.executable, str(here / t)], capture_output=True, text=True)
    lines = (r.stdout + r.stderr).splitlines()
    p = sum(1 for l in lines if l.startswith("PASS"))
    f = sum(1 for l in lines if l.startswith("FAIL"))
    total += p
    ok = r.returncode == 0 and f == 0
    failed += 0 if ok else 1
    print(f"{'OK  ' if ok else 'FAIL'} {t}: {p} PASS, {f} FAIL (exit {r.returncode})")
print(f"TOTAL: {total} PASS across {len(TOOLS)} tools; {failed} tool(s) failed")
print("Dart/Flutter tests: NOT executed by this script.")
sys.exit(1 if failed else 0)

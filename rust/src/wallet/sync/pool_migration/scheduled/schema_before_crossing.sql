CREATE TABLE vizor_migration_runs (
            run_id TEXT PRIMARY KEY,
            account_uuid TEXT NOT NULL,
            network TEXT NOT NULL,
            db_fingerprint TEXT NOT NULL,
            phase TEXT NOT NULL,
            created_at_ms INTEGER NOT NULL,
            updated_at_ms INTEGER NOT NULL,
            target_values_json TEXT NOT NULL DEFAULT '[]',
            schedule_json TEXT NOT NULL DEFAULT '[]',
            timing_policy TEXT NOT NULL DEFAULT 'standard',
            preparation_timing_policy TEXT NOT NULL DEFAULT 'immediate',
            proof_retry_height INTEGER,
            signed_schedule_origin_height INTEGER,
            initial_schedule_rebased_origin_height INTEGER,
            last_error TEXT
        , recovery_schedule_origin_height INTEGER, recovery_schedule_max_block_offset INTEGER);
CREATE INDEX idx_vizor_migration_runs_active
            ON vizor_migration_runs(account_uuid, network, phase, created_at_ms);
CREATE TABLE vizor_migration_prepared_notes (
            run_id TEXT NOT NULL,
            txid_hex TEXT NOT NULL,
            output_index INTEGER NOT NULL,
            value_zatoshi INTEGER NOT NULL,
            note_version INTEGER NOT NULL,
            nullifier_hex TEXT,
            lock_state TEXT NOT NULL DEFAULT 'locked',
            PRIMARY KEY (run_id, txid_hex, output_index)
        );
CREATE TABLE vizor_migration_pending_txs (
            run_id TEXT NOT NULL,
            txid_hex TEXT PRIMARY KEY,
            part_index INTEGER,
            encrypted_raw_tx TEXT NOT NULL,
            target_height INTEGER NOT NULL,
            anchor_boundary_height INTEGER,
            expiry_height INTEGER NOT NULL,
            value_zatoshi INTEGER NOT NULL,
            fee_zatoshi INTEGER NOT NULL,
            selected_note_txid TEXT NOT NULL,
            selected_note_output_index INTEGER NOT NULL,
            selected_note_value INTEGER NOT NULL,
            scheduled_at_ms INTEGER NOT NULL,
            schedule_start_height INTEGER,
            scheduled_height INTEGER NOT NULL DEFAULT 0,
            original_scheduled_height INTEGER,
            broadcast_attempted INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL,
            metadata_json TEXT NOT NULL
        , rebuild_block_offset INTEGER);
CREATE INDEX idx_vizor_migration_pending_due
            ON vizor_migration_pending_txs(status, scheduled_at_ms);
CREATE TABLE vizor_migration_signed_child_pczts (
            run_id TEXT NOT NULL,
            message_id TEXT NOT NULL,
            child_index INTEGER NOT NULL,
            encrypted_base_pczt TEXT NOT NULL,
            encrypted_compact_sigs TEXT NOT NULL,
            target_height INTEGER NOT NULL,
            anchor_boundary_height INTEGER,
            expiry_height INTEGER NOT NULL,
            scheduled_height INTEGER,
            value_zatoshi INTEGER NOT NULL,
            fee_zatoshi INTEGER NOT NULL,
            selected_note_json TEXT NOT NULL,
            metadata_json TEXT NOT NULL,
            PRIMARY KEY (run_id, message_id)
        );
CREATE INDEX idx_vizor_migration_signed_child_run
            ON vizor_migration_signed_child_pczts(run_id, child_index);
CREATE TABLE vizor_migration_retained_orchard_anchors (
            network TEXT NOT NULL,
            run_id TEXT NOT NULL,
            checkpoint_height INTEGER NOT NULL,
            owns_retention INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (network, run_id, checkpoint_height)
        );
CREATE INDEX idx_vizor_migration_retained_anchor_height
            ON vizor_migration_retained_orchard_anchors(network, checkpoint_height);
CREATE UNIQUE INDEX idx_vizor_migration_pending_part
             ON vizor_migration_pending_txs(run_id, part_index)
             WHERE part_index IS NOT NULL;
CREATE INDEX idx_vizor_migration_pending_height_due
             ON vizor_migration_pending_txs(status, scheduled_height);
CREATE TABLE vizor_migration_denomination_stages (
            run_id TEXT NOT NULL,
            stage_index INTEGER NOT NULL,
            encrypted_base_pczt TEXT NOT NULL,
            encrypted_compact_sigs TEXT NOT NULL,
            encrypted_raw_tx TEXT,
            expected_txid_hex TEXT NOT NULL,
            target_height INTEGER NOT NULL,
            scheduled_height INTEGER NOT NULL DEFAULT 0,
            broadcast_not_before_height INTEGER,
            broadcast_attempted INTEGER NOT NULL DEFAULT 0,
            expiry_height INTEGER NOT NULL,
            fee_zatoshi INTEGER NOT NULL,
            confirmed_mined_height INTEGER,
            confirmed_block_hash BLOB,
            status TEXT NOT NULL CHECK (
                status IN ('awaiting_inputs', 'pending', 'broadcasted', 'confirmed')
            ),
            PRIMARY KEY (run_id, stage_index),
            UNIQUE (run_id, expected_txid_hex),
            CHECK (
                (status = 'awaiting_inputs' AND encrypted_raw_tx IS NULL)
                OR
                (status IN ('pending', 'broadcasted')
                 AND encrypted_raw_tx IS NOT NULL)
                OR
                status = 'confirmed'
            ),
            CHECK (
                (status != 'confirmed'
                 AND confirmed_mined_height IS NULL
                 AND confirmed_block_hash IS NULL)
                OR
                (status = 'confirmed'
                 AND confirmed_mined_height IS NOT NULL
                 AND confirmed_block_hash IS NOT NULL
                 AND length(confirmed_block_hash) = 32)
            )
        );
CREATE INDEX idx_vizor_migration_denomination_stages_status
            ON vizor_migration_denomination_stages(run_id, status, stage_index);
CREATE TABLE vizor_migration_denomination_stage_inputs (
            run_id TEXT NOT NULL,
            stage_index INTEGER NOT NULL,
            input_order INTEGER NOT NULL,
            txid_hex TEXT NOT NULL,
            output_index INTEGER NOT NULL,
            value_zatoshi INTEGER NOT NULL,
            note_version INTEGER NOT NULL,
            nullifier_hex TEXT,
            PRIMARY KEY (run_id, stage_index, input_order),
            UNIQUE (run_id, txid_hex, output_index),
            FOREIGN KEY (run_id, stage_index)
                REFERENCES vizor_migration_denomination_stages(run_id, stage_index) ON DELETE CASCADE
        );
CREATE INDEX idx_vizor_migration_denomination_inputs_stage
            ON vizor_migration_denomination_stage_inputs(run_id, stage_index, input_order);
CREATE TABLE vizor_migration_denomination_stage_outputs (
            run_id TEXT NOT NULL,
            stage_index INTEGER NOT NULL,
            output_order INTEGER NOT NULL,
            output_index INTEGER NOT NULL,
            value_zatoshi INTEGER NOT NULL,
            note_version INTEGER NOT NULL,
            kind TEXT NOT NULL CHECK (kind IN ('migration', 'change', 'continuation')),
            part_index INTEGER,
            PRIMARY KEY (run_id, stage_index, output_order),
            UNIQUE (run_id, stage_index, output_index),
            FOREIGN KEY (run_id, stage_index)
                REFERENCES vizor_migration_denomination_stages(run_id, stage_index) ON DELETE CASCADE
        );
CREATE INDEX idx_vizor_migration_denomination_outputs_stage
            ON vizor_migration_denomination_stage_outputs(run_id, stage_index, output_order);

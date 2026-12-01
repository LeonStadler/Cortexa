-- Historical DDL from commit 20f5b7b1b9ef5e7ed4f0ca1010a0b5a5c1922714.
-- The config_snapshot blob is replaced from snapshot-v1.json by the test.
CREATE TABLE jobs (
    id TEXT PRIMARY KEY NOT NULL,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL,
    state TEXT NOT NULL CHECK(state IN ('capturing','processing','interrupted','failed','readyForReview','completed','deleting')),
    active_result_revision_id TEXT
);
CREATE INDEX jobs_created_at_idx ON jobs(created_at DESC);
CREATE TABLE attempts (
    id TEXT PRIMARY KEY NOT NULL,
    job_id TEXT NOT NULL REFERENCES jobs(id) ON DELETE CASCADE,
    pipeline TEXT NOT NULL CHECK(pipeline IN ('live','finalize','reprocess')),
    state TEXT NOT NULL CHECK(state IN ('queued','running','interrupted','failed','succeeded','cancelled')),
    config_snapshot BLOB NOT NULL,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL,
    checkpoint_stage TEXT,
    checkpoint_offset INTEGER NOT NULL CHECK(checkpoint_offset >= 0),
    failure_message TEXT
);
CREATE INDEX attempts_job_idx ON attempts(job_id, created_at);
CREATE TABLE result_revisions (
    id TEXT PRIMARY KEY NOT NULL,
    job_id TEXT NOT NULL REFERENCES jobs(id) ON DELETE CASCADE,
    attempt_id TEXT NOT NULL REFERENCES attempts(id) ON DELETE CASCADE,
    version INTEGER NOT NULL CHECK(version > 0),
    transcript TEXT NOT NULL,
    created_at REAL NOT NULL,
    is_active INTEGER NOT NULL DEFAULT 0 CHECK(is_active IN (0,1)),
    UNIQUE(job_id, version)
);
CREATE UNIQUE INDEX one_active_revision_per_job_idx
    ON result_revisions(job_id) WHERE is_active = 1;

INSERT INTO jobs(id, created_at, updated_at, state, active_result_revision_id)
VALUES (
    '11111111-1111-4111-8111-111111111111',
    1700000000.0,
    1700000002.0,
    'completed',
    '33333333-3333-4333-8333-333333333333'
);
INSERT INTO attempts(
    id, job_id, pipeline, state, config_snapshot, created_at, updated_at,
    checkpoint_stage, checkpoint_offset, failure_message
)
VALUES (
    '22222222-2222-4222-8222-222222222222',
    '11111111-1111-4111-8111-111111111111',
    'live',
    'succeeded',
    X'__SNAPSHOT_JSON_HEX__',
    1700000000.0,
    1700000001.0,
    'complete',
    32000,
    NULL
);
INSERT INTO result_revisions(
    id, job_id, attempt_id, version, transcript, created_at, is_active
)
VALUES (
    '33333333-3333-4333-8333-333333333333',
    '11111111-1111-4111-8111-111111111111',
    '22222222-2222-4222-8222-222222222222',
    1,
    'Historisches Transkript',
    1700000001.0,
    1
);
PRAGMA user_version = 2;

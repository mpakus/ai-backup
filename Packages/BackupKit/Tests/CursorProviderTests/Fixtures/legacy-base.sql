BEGIN;
CREATE TABLE composerHeaders (
    composerId TEXT PRIMARY KEY,
    workspaceId TEXT,
    createdAt INTEGER,
    lastUpdatedAt INTEGER,
    isArchived INTEGER,
    isSubagent INTEGER,
    recency INTEGER,
    checkpointAt INTEGER,
    subagentTypeName TEXT,
    value TEXT
);
CREATE TABLE cursorDiskKV (key TEXT UNIQUE, value BLOB);
CREATE TABLE ItemTable (key TEXT UNIQUE, value BLOB);

INSERT INTO composerHeaders (composerId, workspaceId, createdAt, lastUpdatedAt, isArchived, isSubagent, value)
VALUES
    ('fixture-chat', 'fixture-workspace', 1000, 2000, 1, 0, '{"name":"Synthetic archived chat"}'),
    ('fixture-unlinked-child', 'fixture-workspace', 1000, 2000, 0, 1, '{"name":"Synthetic unlinked child"}');

INSERT INTO cursorDiskKV (key, value) VALUES
    ('composerData:fixture-chat', '{"composerId":"fixture-chat","fullConversationHeadersOnly":[{"bubbleId":"prompt-z"},{"bubbleId":"answer-m"}]}'),
    ('bubbleId:fixture-chat:answer-m', '{"bubbleId":"answer-m","type":2,"text":"Before migration"}'),
    ('bubbleId:fixture-chat:prompt-z', '{"bubbleId":"prompt-z","type":1,"text":"Synthetic prompt"}');

COMMIT;

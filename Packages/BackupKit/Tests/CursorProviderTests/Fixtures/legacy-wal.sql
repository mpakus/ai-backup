BEGIN;
INSERT INTO cursorDiskKV (key, value) VALUES
    ('bubbleId:fixture-chat:final-turn', '{"bubbleId":"final-turn","type":2,"text":"WAL-only final turn · café"}'),
    ('fixture.unrelated', 'CURSOR_KV_SENTINEL_DO_NOT_EXPORT');
INSERT INTO ItemTable (key, value) VALUES ('fixture.settings', 'SETTINGS_SENTINEL_DO_NOT_EXPORT');
UPDATE cursorDiskKV
SET value = '{"composerId":"fixture-chat","fullConversationHeadersOnly":[{"bubbleId":"prompt-z"},{"bubbleId":"answer-m"},{"bubbleId":"final-turn"}]}'
WHERE key = 'composerData:fixture-chat';
UPDATE composerHeaders SET lastUpdatedAt = 3000 WHERE composerId = 'fixture-chat';
COMMIT;

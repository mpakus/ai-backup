# Move a chat backup to another computer

AI Backup 0.5.2 can create a separate encrypted vault containing one verified backup version and send later changes as encrypted delta files. A Mac creates the transfers. The Mac app and the command-line reader on macOS and Ubuntu Linux can apply them. Windows remains unverified.

## On the source Mac

1. Choose **Restore → Open Backup…**, unlock a standalone `.aibackup` or a versioned `.aivault` and open the version you want.
2. Select **Prepare Migration…**. Check the date, agents, number of chats, saved source bytes, estimated vault size and omissions. **Every chat in that version is included**, even if only one transcript is highlighted. To move fewer chats, make a separate backup with a narrower selection first.
3. Set and confirm the migration password. Store it separately. A new salt and new key protect this copy. No account, schedule or Keychain item transfers with it.
4. Choose a separate folder. AI Backup creates `AI Backup.aivault`, reopens it, checks its one version against the original and publishes it only after verification. Existing vaults and SQLite companion files block the save. Choose another folder if this happens.
5. Use **Show in Finder**, copy the closed file to the destination computer and verify it there before deleting anything. A partial backup keeps its omissions. Saved source files can contain sensitive information beyond the displayed messages.

Keep the exported vault on the source Mac if you plan to [send changes](#send-changes-after-the-first-copy). Each new **Prepare Migration…** export uses a fresh key. Even the same password and conversation history cannot make two independent exports interchangeable.

## On another Mac

Choose **Restore → Open Backup…**, unlock the copied vault with the migration password, open its only version and check the final reply. The original agent, source profile and source Mac are unnecessary.

## On Linux

The reader is distributed as source in [Packages/BackupKit](../Packages/BackupKit). The tested environment was Swift 6.2.4 on Ubuntu 24.04, with `libsqlite3-dev` and `pkg-config`. Swift Package Manager fetches Swift Crypto for the initial build. Build on the target architecture or in a matching environment before taking the machine offline.

From the project root, run the following commands. RTK is the repository's command wrapper. The executable itself has no RTK dependency.

```sh
rtk proxy swift build --package-path Packages/BackupKit -c release --product vault-reader
rtk proxy Packages/BackupKit/.build/release/vault-reader --help
```

Run the built executable from a terminal in a private directory. It requests the vault password on standard input. The examples assume the copied vault is in the project root. Keep the password out of command arguments and shell history.

```sh
rtk proxy Packages/BackupKit/.build/release/vault-reader list "AI Backup.aivault"
rtk proxy Packages/BackupKit/.build/release/vault-reader verify "AI Backup.aivault" --all
rtk proxy Packages/BackupKit/.build/release/vault-reader export "AI Backup.aivault" --latest --output recovered
```

- **list** authenticates version summaries and prints IDs, dates, agents, chat counts and partial status. It does not print conversations.
- **verify** authenticates and reconstructs each version, including referenced source bytes, and checks message and source hashes. It does not export files.
- **export** verifies the chosen version and writes one plaintext Markdown file per chat. A partial version includes `Capture notes.md`. Supply a new folder name in an existing private directory. Existing folders are refused. Stored paths and titles are never used as filenames.

For an older version, replace `--latest` with `--version` followed by the UUID printed by **list**. If any summary is damaged, choose an intact version explicitly. If a needed data block is damaged, recover from a separate copy. Verify the last reply and any warnings in the exported files.

The reader accepts `.aivault` files. Convert Apple Encrypted Archives on a Mac first. The reader leaves agent profiles untouched. Only the explicit **apply** command writes to the receiving vault.

## Send changes after the first copy

Use one source Mac. Save further incremental or scheduled backups into the folder of the **same vault you copied**. Leave the receiver’s copy for recovery. Keep a separate verified copy before applying updates.

For example, the receiver might have Monday’s backup. The Mac saved Tuesday’s and Wednesday’s backups. You can send Wednesday directly from Monday. This adds Wednesday and keeps Monday. Tuesday stays on the source. If you want all three, send Monday → Tuesday first and then Tuesday → Wednesday.

1. Check the receiver’s latest version ID using **Restore → Open Backup…** or the reader’s **list** command. The first row is the most recently added version.
2. Unlock the source vault. In **Choose a version**, select **Export Changes…**. The vault needs at least two versions. Choose the target under **Send** and the receiver’s latest version under **Base**.
3. Select **Review Changes**. Check the full IDs, date, agents, number of chats, partial warnings and transfer size. The target includes its saved source files. A zero-block update still carries the version’s index. Choose **Back** to skip it. A small edit can shift many block boundaries, so compare the transfer size with a full copy.
4. Choose **Save Changes…**, then select a folder. Existing files are never overwritten. Copy the verified `.aidelta` to the receiver. The filename includes the first eight characters of each version ID.

![Choose a version showing the two dates, version IDs and Export Changes and Apply Changes controls](images/ai-backup-versions.png)

![Export Changes showing the selected base, target and estimated transfer size](images/ai-backup-changes.png)

### Apply on a Mac

A `.aidelta` contains only part of a backup. Opening it directly shows instructions for finding the receiving vault. In **Restore → Open Backup…**, unlock the receiver’s `.aivault`, choose **Apply Changes…** in the version list and open the delta. Review the proposed target, then choose **Apply to Vault…** and grant access to the folder containing the unlocked vault. SQLite needs the folder to save changes safely. Open both versions and check the final reply and any capture notes.

If AI Backup confirms that it saved the changes but could not refresh the list, reopen the vault and check the target ID before retrying.

### Apply on Linux

Use the reader from version 0.5.0 or later in a writable private folder. Replace the example filename with the transferred file. Enter the **vault password** when prompted.

```sh
rtk proxy Packages/BackupKit/.build/release/vault-reader apply "AI Backup.aivault" "11111111 to 33333333.aidelta"
rtk proxy Packages/BackupKit/.build/release/vault-reader verify "AI Backup.aivault" --all
rtk proxy Packages/BackupKit/.build/release/vault-reader list "AI Backup.aivault"
```

Both versions can be read after disconnecting the transfer drive. Applying an identical update again verifies the existing version and leaves the file unchanged.

### When the base is missing or different

- **Wrong base or different history** · Retain the receiver’s vault. If both machines share a valid latest receiver version, export another delta from that version. Otherwise transfer a complete, closed vault to a separate folder. Verify it before using it.
- **Lost or damaged vault** · A delta needs its original base. Recover a verified full copy or prepare a fresh migration on the source. A fresh migration starts a new sequence of updates.
- **Damaged transfer, cancellation or low space** · Reopen the receiving vault and verify its history. Recopy damaged files or free space before retrying. Keep all originals until recovery has been checked.

[Vault v1 format](vault-v1.md) · [Verification record](compatibility.md) · [Schedule behavior](schedules.md)

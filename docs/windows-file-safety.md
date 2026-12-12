# Windows file safety: design note (compile mission, call 6)

Status: proposal, waiting for Samuel. Security-relevant, so no code until he decides.

## The problem
Two places open untrusted files in ways that only exist on Unix:
- api propresenter (bring.rs file_bytes, workspace.rs Scratch). These use rustix open with
  O_NOFOLLOW|O_NONBLOCK, so a planted symlink or FIFO can't redirect or hang the read. The scratch
  folder is created with mode 0700.
- engine sync (sync.rs, sync/carry.rs). The library folder is opened once as a directory fd, and
  everything below it is reached through openat/renameat on that fd, so a folder or link swapped in
  after the check is never followed (TOCTOU-safe). Chunks are re-checked by inode, size and mtime.

Windows has no rustix fs, no O_NOFOLLOW and no dir-fd *at() calls in std.

## Options
A. Native Win32 equivalents (recommended).
   - Open files with CreateFileW and FILE_FLAG_OPEN_REPARSE_POINT, then refuse if
     GetFileInformationByHandleEx says the result is a reparse point or not a regular disk file
     (FILE_ATTRIBUTE_REPARSE_POINT, or GetFileType != FILE_TYPE_DISK).
   - Sync gets a folder handle opened with FILE_FLAG_BACKUP_SEMANTICS and no share-delete, so the
     folder can't be renamed or swapped while held. Children are opened relative to it with
     NtCreateFile using RootDirectory (the Windows openat), or failing that, the real path from
     GetFinalPathNameByHandleW is re-checked after every open.
   - Seen uses the file index (nFileIndexHigh/Low) instead of the inode.
   - Scratch folders go under the user's LocalAppData temp with an owner-only DACL.
   - Cost: a small Windows module per crate behind cfg(windows), using the windows-sys crate.
     This keeps today's guarantees.
B. Path-based with a check after opening.
   - Use std::fs, then compare the handle's final path and attributes with what was asked for.
   - Cheaper, but leaves a race window between the check and the use in sync. That is the hole the
     Unix design was built to close.
C. Refuse on Windows.
   - ProPresenter import and folder sync report "not available on Windows yet".
   - Safe and quick, but two features are missing on Windows.

## Recommendation
Ship C first, so Windows builds without weakening anything. Then build A for both
places, with the same loops (xml-flood, sync, sync-media-folder) ported to run on Windows. Don't ship B.

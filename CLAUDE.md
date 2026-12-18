<!-- helm-features:begin -->
# Idea index (`features.json`)

`features.json` in the repo root records, for the owner, what each feature solves, whether it
is built, where it lives and how to use it. Helm shows all projects' files in one list.

- **Before building a new idea,** search every project: `helm features <words>`. Try the
  problem in a few different words. Then tell the owner, before writing code, whether it
  already exists (and how to use it), is partly built (and what is missing), or is new.
  Without the `helm` command, read `features.json` here and in the neighbouring repos.
- **When the owner wants to keep an idea for later,** add it with status `planned`.
- **When your work changes what the owner can use,** update its entry in the same branch:
  `status`, `surfaces`, `how_to_use`, `where` and `gap`. Check the code, not the task board.
  - `built`: usable once this branch is merged.
  - `partial`: something is missing. Say what in `gap`. A feature with a command or API but
    no screen in a project that has an app is `partial`.
  - `unmerged`: exists only on a branch that is staying unmerged.
  - `planned`: idea, research or contract only.
- **`group` is the area it belongs to,** as the owner would say it ("Music and sound"). Reuse a
  group already in the file; add one only when none fits, and keep a project to about eight.
  Helm's overview describes the project with these names.
- **`how_to_use` is the exact command or click path.** Keep every field to a line or two, with
  repo-relative paths and no personal details.
- **Before you finish,** run `helm check-features .`, then give the owner a way to try the
  feature in about two minutes. Never say the owner has tested something: only they tick that,
  in Helm.
- **If nothing the owner can use changed,** put `Features: none (<why>)` on its own line in a
  commit message. `tasks/submit.sh`, where the repo has it, refuses work that has neither.
<!-- helm-features:end -->

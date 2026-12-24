# The Bynk canary

The canary re-runs the checks of every enrolled Bynk example repository, and
every enrolled action repository, against a Bynk release. When a release breaks
one, it opens an issue there, and closes the issue again once the canary passes.
When a newer release passes, it opens a pull request there moving the
repository's pin to it.

## How it fits together

```mermaid
flowchart LR
  bynk["bynk-lang/bynk<br/>release workflow"] -- "repository_dispatch<br/>bynk-release {version}" --> D
  cron["weekly schedule"] --> D
  hand["workflow_dispatch<br/>{version, repos}"] --> D
  subgraph org [bynk-lang/.github]
    D["dispatch-canary.yml<br/>resolve version once"]
    R[("canary/repos.json")]
    C["canary.yml<br/>(reusable)"]
    R -.-> D
  end
  D -- "repository_dispatch bynk-canary<br/>{version, reason}<br/>(GitHub App token)" --> E1["example repo<br/>bynk-canary.yml"]
  D -- " " --> E2["action repo<br/>bynk-canary.yml"]
  E1 -- "uses @v1" --> C
  E2 -- "uses @v1" --> C
  C --> I["canary issue<br/>open / comment / close"]
  C -- "bump App token" --> P["bump pull request<br/>BYNK_VERSION → release"]
  C -. "OIDC token (id-token: write)" .-> B["compat board<br/>POST /v2/runs"]
```

| Part | What it does |
| --- | --- |
| [`repos.json`](repos.json) | The registry: every enrolled repository and its `kind` (`example`, `action`, `app` or `book`). Validated against [`repos.schema.json`](repos.schema.json) on every pull request. |
| [`dispatch-canary.yml`](../.github/workflows/dispatch-canary.yml) | The one central trigger. It resolves `latest` to an exact version **once**, so every repository tests the same release, then sends each one a `bynk-canary` `repository_dispatch`. A failed dispatch doesn't stop the rest; every result goes in the job summary, and the run fails at the end if any dispatch failed. |
| [`bynk-canary.yml`](../workflow-templates/bynk-canary.yml) (starter workflow) | What each enrolled repository adds. It listens for `bynk-canary` (and `workflow_dispatch`), and calls `canary.yml`. It has no `schedule` of its own. |
| [`canary.yml`](../.github/workflows/canary.yml) | The reusable workflow. It resolves the version with `setup-bynk`, runs `bynk-ci` and/or a `bynk-deploy` dry run at that exact version, then a result job opens, updates or closes the `canary` issue ([`scripts/issue.sh`](scripts/issue.sh)) and sends the optional report ([`scripts/report.sh`](scripts/report.sh)). With `bump`, a pass also proposes moving the pin ([`scripts/bump.sh`](scripts/bump.sh)). Its outputs are `result` (`pass` or `fail`) and `bynk-version`. |

### Issues

On failure (with `open-issue`, the default), the result job opens an issue
labelled `canary` called **Canary: fails with Bynk \<version\>**, creating the
label if it is missing. If a `canary` issue is already open, it comments on that
issue instead, so there is one issue per break, not one per run. On the next
pass it comments that the canary passes with the new version and closes the
issue. All of this goes through `gh api` and REST endpoints only.

### Pin bumps

Each enrolled repository keeps its Bynk version in one file, `BYNK_VERSION`
at its root, holding one exact version such as `v0.404.0`. Its workflows read
it (`version-file: BYNK_VERSION` on setup-bynk, bynk-ci and bynk-deploy), so
there is one pin to move. A version that can't be read from the file, in a
README sample or a book's metadata say, goes on a line that also says
`bynk-pin`, in a comment:

```yaml
version: 0.404.0   # bynk-pin
```

With `bump: true`, when the canary passes on the default branch with a final
release newer than `BYNK_VERSION`, the bump job:

1. writes the release to `BYNK_VERSION` (keeping its leading `v`, or its lack
   of one), and to the first version on each line marked `bynk-pin`. Every
   other version in the repository is left alone, such as a minimum version
   in a README or a fixture's;
2. commits that as the bump App's bot, and force-pushes `canary/bynk-v<version>`;
3. opens a pull request onto the default branch, **Move to Bynk \<version\>**,
   or leaves the open one for that release, updated. Its own checks run at
   the new version, because the App's push starts them;
4. closes any bump pull request for an older release as superseded, and
   deletes its branch;
5. with `bump-auto-merge: true`, turns on auto-merge, so the pull request is
   squash-merged once its checks pass. That needs "Allow auto-merge" and
   squash merging in the repository's settings; without them, the job warns
   and the pull request waits for a person.

If someone has pushed to an open bump's branch (a fix the release needs, say,
or a line the marker can't reach), a later canary run for the same release
leaves the branch alone, with a notice, rather than pushing over it. A branch
with only the bot's commits is rebuilt on the current default branch.

A pre-release, the release already pinned, or an older one does nothing. A pin
on a pre-release (`v1.0.0-rc.26`) moves to its final release (`v1.0.0`). A
repository with `bump: true` but no `BYNK_VERSION` gets a warning. A release
that fails the canary gets the issue instead, and its pin stays put until
someone fixes the break and a later pass proposes it.

The bump goes through a GitHub App, not `GITHUB_TOKEN`: the org doesn't let
`GITHUB_TOKEN` open pull requests, and a pull request it opened would start
no workflows. The App's client id and private key are the organisation
secrets `BUMP_APP_ID` and `BUMP_APP_KEY`, which the caller passes by name,
not with `secrets: inherit` (which would also hand the called workflow every
other secret the caller can see):

```yaml
    secrets:
      BUMP_APP_ID: ${{ secrets.BUMP_APP_ID }}
      BUMP_APP_KEY: ${{ secrets.BUMP_APP_KEY }}
```

The App needs **Contents** and **Pull requests**: read and
write, on every repository that turns `bump` on. Without the secrets, the job
warns and skips.

### `canary.yml` inputs

| Input | Default | |
| --- | --- | --- |
| `version` | `latest` | Exact (`0.303.4`) or `latest`. |
| `working-directory` | `.` | The project root (holds `bynk.toml`). |
| `source` | `src` | Passed to `bynk-ci`. Use `.` for a project with a `tests/` directory: `bynk test src` does not see `tests/`. |
| `ci` | `true` | Run `bynk-ci`. |
| `format` | `true` | Run `bynk-ci`'s format check. On a directory `source`, it needs Bynk 0.307.0 or later; see [below](#bynk-ci-and-directories). |
| `deploy-dry-run` | `false` | Also run `bynk-deploy@v2` with `dry-run: "true"`. This is offline, so it needs no Cloudflare credentials. |
| `open-issue` | `true` | Manage the `canary` issue. |
| `kind` | `example` | The repository's kind in `repos.json` (`example`, `action`, `app` or `book`), sent in the report. |
| `upstream-result` | empty | The result of checks the caller ran in its own jobs at the same version, as `needs.<job>.result`. Anything but `success` or `skipped` fails the canary, except checks [cancelled because no runner took them](#the-callers-own-checks); empty means the caller runs none. See [the caller's own checks](#the-callers-own-checks). |
| `report` | `true` | Report the result to the compat board, authenticated by the run's GitHub OIDC token. The self-test turns it off. |
| `board-url` | `https://compat-board.bynk-lang.workers.dev` | Where an OIDC report goes (`<board-url>/v2/runs`), and the token's audience. |
| `fail-run` | `true` | Fail the run when the checks fail. The self-test turns it off for its deliberately broken fixture. |
| `bump` | `false` | Propose moving `BYNK_VERSION` to a newer release that passes. See [pin bumps](#pin-bumps). Needs the two bump secrets passed by name (see [pin bumps](#pin-bumps)). |
| `bump-auto-merge` | `false` | Turn on auto-merge for the bump pull request. |
| `pin-file` | `BYNK_VERSION` | The file `bump` moves, for a repository that keeps its Bynk version in another one. It holds one exact version too. |
| `canary-ref` | `v1` | The ref of this repository to take `scripts/` from. A reusable workflow cannot see the ref it was called at, so keep this in step with the `@ref` you call. |

The secrets `BUMP_APP_ID` and `BUMP_APP_KEY` are the bump App's, which the
caller passes by name from the organisation. `report-url` and `report-key`
are ignored, and declared only so callers that still pass them keep working.

The caller must grant `contents: read`, `issues: write` and `id-token: write`,
even with `open-issue: false` and `report: false`, because the result job asks
for them.

### bynk-ci and directories

`bynk-ci` passes `source` to `bynk fmt --check`. `bynk fmt` accepts a
directory from **Bynk 0.307.0** ([bynk-lang/bynk#1753](https://github.com/bynk-lang/bynk/issues/1753)),
and checks the same files `bynk check` does. Before 0.307.0 it took files only,
so a run pinned to an older version with a directory `source` fails its format
check with "Is a directory". Set `format: false` for those.

### The caller's own checks

Some repositories test more than bynk-ci and a dry run can. bynk-deploy, for
example, asserts on the deploy plan's JSON. To run those tests at the canary's
version and have them count towards the same `canary` issue:
1. make the test workflow callable (`on: workflow_call`, with a `version` input);
2. call it from the canary workflow at the dispatched version;
3. pass its result in as `upstream-result`.

```yaml
jobs:
  tests:
    uses: ./.github/workflows/test.yml
    with:
      version: ${{ github.event.client_payload.version || inputs.version || 'latest' }}
  canary:
    needs: tests
    if: ${{ !cancelled() }}
    uses: bynk-lang/.github/.github/workflows/canary.yml@a3e43de009be70aef77cb53e54994b824859a58b # v1.1.3
    with:
      version: ${{ github.event.client_payload.version || inputs.version || 'latest' }}
      upstream-result: ${{ needs.tests.result }}
      # Name the same commit as `uses:` above (see `canary-ref` in the inputs table).
      canary-ref: a3e43de009be70aef77cb53e54994b824859a58b
```

When GitHub has no runner for one of the caller's jobs, it drops the job, and
`upstream-result` is `abandoned` or `cancelled`. If every cancelled job never started and
nothing failed, the result is `inconclusive`: the run warns, but opens or closes
no issue, reports nothing to the board and proposes no bump. Re-run the run's
failed jobs to get a result. A job cancelled after it started, such as one past
its time limit, still counts as a failure.

A repository whose only checks are its own (a book's listings, say) sets
`ci: false` and passes `upstream-result` alone: `canary.yml` still resolves the
version, and keeps the issue and the report.

The dispatcher always sends an exact version, so both jobs test the same
release. A manual run with `latest` resolves the version twice, once in each job.

## Enrolling a repository

1. **Add the starter workflow.** In the repository, open Actions → New workflow
   and choose **Bynk canary** (or copy
   [`workflow-templates/bynk-canary.yml`](../workflow-templates/bynk-canary.yml)).
   Set `kind`, `source`, `working-directory` and `deploy-dry-run` to suit the
   repository, and commit it to the **default branch**:
   `repository_dispatch` only runs workflows there. The template has
   `bump: true`; add a `BYNK_VERSION` file with the version you pin, and point
   the workflows at it (see [pin bumps](#pin-bumps)).
2. **Add a registry entry** to [`repos.json`](repos.json) in a pull request here:

   ```json
   { "repo": "bynk-lang/compat-board", "kind": "example", "description": "Compat board" }
   ```

3. **Install the canary App on the repository** (org settings → GitHub Apps →
   the canary App → Configure → Repository access). Without it, the dispatch
   fails with a 404 that names the repository. Install the bump App there too,
   or the bump job fails to mint its token.

Then run the dispatcher by hand for just that repository (below) and check that
a run appears in its Actions tab. A dispatch that returns success only means
GitHub accepted the event. If nothing runs, the workflow is not on the default
branch or does not listen for `bynk-canary`.

## The GitHub App

`GITHUB_TOKEN` cannot send `repository_dispatch` to another repository, so the
dispatcher uses a GitHub App installation token
([`actions/create-github-app-token`](https://github.com/actions/create-github-app-token)).

1. Create an App owned by `bynk-lang` with **Repository permissions →
   Contents: Read and write** and nothing else (Metadata: Read is added
   automatically). It needs no webhook, no events and no user permissions.
2. Install it on the org, with access to **only the enrolled repositories**.
3. Set two secrets on `bynk-lang/.github`:
   - `CANARY_APP_ID`: the App's **Client ID** (recommended) or its numeric App
     ID. Either works, because the action passes it on as the JWT issuer.
   - `CANARY_APP_PRIVATE_KEY`: a private key generated for the App (the whole
     PEM).

The dispatcher asks for a token with `contents: write` only, and fails with a
clear error if either secret is missing. If there are no targets (an empty
registry, say), it doesn't need the App at all.

## The 60-day rule

GitHub disables scheduled workflows in a public repository after 60 days
without repository activity. Example repositories rarely change, so none of them
runs its own cron: they are all triggered by `repository_dispatch`, which that
rule does not cover.

The dispatcher's weekly `schedule` **is** subject to the rule, because this
repository changes rarely too. After 60 quiet days GitHub will disable it, and
someone has to re-enable it in the Actions tab. That is acceptable, because the
schedule is only a backstop. The durable trigger is the `bynk-release` dispatch
that `bynk-lang/bynk`'s release workflow will send on every release. That is a
separate change, and until it lands the weekly schedule and manual runs are the
only triggers. There are no keep-alive commits.

`bynk-lang/bynk` will send:

```sh
gh api -X POST repos/bynk-lang/.github/dispatches \
  -f event_type=bynk-release -f 'client_payload[version]=0.304.0'
```

with a token that has Contents: write on `bynk-lang/.github`.

## Running it by hand

Every enrolled repository, against the latest release:

```sh
gh workflow run dispatch-canary.yml -R bynk-lang/.github
```

One repository, against an exact version:

```sh
gh workflow run dispatch-canary.yml -R bynk-lang/.github -f version=0.303.4 -f repos=bynk-lang/bynk-deploy
```

Or skip the dispatcher and run one repository's canary directly:

```sh
gh workflow run bynk-canary.yml -R bynk-lang/bynk-deploy -f version=latest
```

## Reporting

The result job POSTs the result to the compat board
(`<board-url>/v2/runs`), authenticated by the **GitHub Actions OIDC token** the
run mints for the board's URL. No secret is involved, so it works in private
repositories too, and the board accepts a report only for the repository whose
run sent it. The payload and both authentication schemes are specified in
[`REPORTING.md`](REPORTING.md). A failed report is only ever a warning.

## Tests

- [`ci.yml`](../.github/workflows/ci.yml) validates `repos.json` (schema, and
  each `repo` once), runs actionlint on every workflow and starter template, and
  shellchecks and unit-tests the scripts ([`test/run.sh`](test/run.sh), with
  `gh` and `curl` replaced by fakes in [`test/bin/`](test/bin)). The bump
  tests push to a local bare repository standing in for `origin`.
- [`canary-self-test.yml`](../.github/workflows/canary-self-test.yml) calls
  `canary.yml` from the same commit against [`test/fixture/`](test/fixture),
  which has one context and one test. It runs at a pinned version (with the
  deploy dry run) and at `latest`, and once with `source: broken`, which has a
  deliberate type error and must report `fail`. A fourth run passes
  `upstream-result: failure` on the passing fixture, and must also report `fail`.
  A fifth turns `ci` off and passes only `upstream-result: success` (a book's
  setup), and must report `pass`.

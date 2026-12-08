# release-tag

Tags and releases every merge to main with a unique version number. It is a GitHub Action that tags every merged pull request with the next patch version and publishes a GitHub release for the tag. While a pull request is open, the summary of its run shows the tag it will get.

The action only uses the GitHub API, so the job needs no checkout step.

## Install

Run this in the root of your repository, then commit the new file:

```bash
mkdir -p .github/workflows && curl -fsSL https://raw.githubusercontent.com/ivanvanderbyl/release-tag/v1/examples/release-tag.yml -o .github/workflows/release-tag.yml
```

It adds this workflow, [`examples/release-tag.yml`](examples/release-tag.yml):

```yaml
name: Release tag

on:
  pull_request:
    types: [opened, reopened, synchronize, closed]
    branches: [main]

permissions:
  contents: write

jobs:
  tag:
    runs-on: ubuntu-latest
    steps:
      - uses: ivanvanderbyl/release-tag@v1
```

## How the version is chosen

- **Next version.** The action finds the highest tag of the form `v<major>.<minor>.<patch>` and adds one to the patch number: after `v0.1.9` comes `v0.1.10`. Tags with a suffix, such as `v0.2.0-rc1`, are ignored.
- **First version.** With no tags yet, the first tag is `v0.1.0`. For a major version above 0 it is `v<major>.0.0`.
- **New minor version.** Push its first tag yourself, for example `git tag v0.2.0 && git push origin v0.2.0`. Later pull requests count up from it.
- **New major version.** Set the `major` input to the new number.
- **Maintenance branches.** A pull request merged into a branch named `v<N>`, such as `v1`, gets a `v<N>` tag whatever the `major` input is, and its release is not marked as the latest. Add the branch to `branches` in the workflow.

## Inputs

| Input | Default | What it does |
| --- | --- | --- |
| `major` | `0` | Major version of the tags for pull requests merged into a branch that is not named `v<N>`. |
| `release` | `true` | Publishes a GitHub release for the tag, with the notes GitHub generates from the pull requests since the previous tag of the same major version. Set it to `false` when another tool creates the release. |
| `token` | `${{ github.token }}` | Token that creates the tag and the release. It needs write access to repository contents. |

## Outputs

| Output | Example | Notes |
| --- | --- | --- |
| `tag` | `v0.1.1` | Empty unless the pull request is merged. |
| `version` | `0.1.1` | The tag without its leading `v`. Empty unless the pull request is merged. |

To build or publish something for the new tag, use the output in a later step or job:

```yaml
    steps:
      - id: tag
        uses: ivanvanderbyl/release-tag@v1
        with:
          release: false
      - if: steps.tag.outputs.tag != ''
        run: ./publish.sh "${{ steps.tag.outputs.version }}"
```

## What to know

- **Other workflows do not start.** GitHub does not start workflows for a tag or release that was created with the default token. A workflow with `on: push: tags` or `on: release` therefore does not run for these tags. Do that work in the same workflow, using the `tag` output, or pass a personal access token or a GitHub App token as `token`.
- **Pull requests from forks.** GitHub gives their `pull_request` runs a read-only token, so the tag cannot be created and the run fails when the pull request is merged. The action does not check out or run code from the pull request. If no other step of the job does either, you can use the `pull_request_target` event instead, which runs with a token that can write.
- **Pull requests merged at the same moment.** Each gets its own tag. When another run creates a tag first, the action reads the tags again and takes the next one, so the workflow needs no `concurrency` setting.
- **Running the job again.** A merge commit that already has a version tag keeps it, and a release that already exists is left alone. If the release step failed, running the job again creates the release for the same tag.
- **Runner.** The action needs `bash` and the GitHub CLI, `gh`. GitHub-hosted runners have both.

## Publish this action to GitHub Marketplace

The release workflow creates the version tag and GitHub release. GitHub requires a repository owner to publish the action to Marketplace from the release form. The release API does not provide this option.

1. Open the release editor from the **GitHub Marketplace** section of the release run summary.
2. Select **Publish this Action to the GitHub Marketplace**. If the checkbox is disabled, accept the GitHub Marketplace Developer Agreement first.
3. Choose **Continuous integration** as the primary category and save the release. GitHub requires two-factor authentication for this step.

See [GitHub's Marketplace publishing requirements](https://docs.github.com/en/actions/how-tos/create-and-publish-actions/publish-in-github-marketplace) if the form reports a metadata problem.

## Development

`bash test.sh` runs the tests, which use a fake `gh` and make no network calls.

## License

[MIT](LICENSE)

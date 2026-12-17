const blogWorkflowPath = '.github/workflows/onenote-blog.yml';

String blogWorkflowYaml({
  required String branch,
  required String deployRepo,
  required String deployBranch,
}) =>
    '''
name: onenote-blog

on:
  push:
    branches: [$branch]
    paths:
      - 'source/**'
      - '_config.yml'
      - '_config.*.yml'
      - 'package.json'
      - 'package-lock.json'
      - 'themes/**'
  workflow_dispatch:

concurrency:
  group: onenote-blog-deploy
  cancel-in-progress: false

jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-node@v4
        with:
          node-version: 20
          cache: npm
      - run: npm ci
      - run: npx hexo generate
      - name: Push site to $deployRepo
        env:
          DEPLOY_TOKEN: \${{ secrets.DEPLOY_TOKEN }}
          DEPLOY_REPO: $deployRepo
          DEPLOY_BRANCH: $deployBranch
        run: |
          if [ -z "\$DEPLOY_TOKEN" ]; then
            echo "missing secrets.DEPLOY_TOKEN (PAT with repo scope on \$DEPLOY_REPO)" >&2
            exit 1
          fi
          cd public
          touch .nojekyll
          git init -b "\$DEPLOY_BRANCH"
          git config user.name "onenote-blog"
          git config user.email "onenote-blog@users.noreply.github.com"
          git add -A
          git commit -m "Site updated: \$(date '+%Y-%m-%d %H:%M:%S')"
          git push -f "https://x-access-token:\${DEPLOY_TOKEN}@github.com/\${DEPLOY_REPO}.git" "\$DEPLOY_BRANCH"
''';
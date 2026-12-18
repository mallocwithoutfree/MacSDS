#!/bin/sh
# Publishes the tree of main to the public repo github.com/mallocwithoutfree/MacSDS as one new
# commit, without the private notes (CLAUDE.md, docs/STATUS.md, docs/superpowers/,
# docs/home-sessions/), the same set as the source download on bigjim.tv. The public repo has
# its own history: one commit per publish. Run from the working copy; needs `gh` logged in as
# mallocwithoutfree. Refuses if the tree holds a mail address, a home path or a serial number.
set -eu

public=https://github.com/mallocwithoutfree/MacSDS.git
repo=$(git rev-parse --show-toplevel)
cd "$repo"
version=$(sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([0-9.]*\)"\{0,1\}.*/\1/p' App/project.yml | head -1)
token=$(gh auth token --user mallocwithoutfree)
# Author and co-author as in this repo (no address is written into the script itself).
email=$(git config --local --get user.email)
coauthor=$(git log -1 --format='%(trailers:key=Co-Authored-By)' main)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

git -c credential.helper= clone -q "$public" "$work/pub"
cd "$work/pub"
git ls-files -z | xargs -0 rm -f
git -C "$repo" archive main | tar -x -C .
rm -rf docs/STATUS.md docs/superpowers docs/home-sessions
find . -path ./.git -prune -o -name CLAUDE.md -print | xargs rm -f

# Nothing private may go out. The test serial numbers are made up (0s and 12345-123456789-1AB).
bad=$(grep -rIEoh --exclude-dir=.git --exclude=publish-public.sh \
    -e '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\.[A-Za-z.]{2,}' -e '/Users/[^ "]*' \
    -e '[0-9]{5}-[0-9]{9}-[0-9A-F]{3}' . |
    sort -u | grep -vxE '00000-000000000-000|12345-123456789-1AB' || true)
if [ -n "$bad" ]; then
    echo "refused: the tree holds a mail address, a home path or a serial number:" >&2
    echo "$bad" >&2
    exit 1
fi

git add -A
if git diff --cached --quiet; then
    echo "The public repo already matches main. Nothing to publish."
    exit 0
fi
git diff --cached --stat | tail -1
git -c user.name=mallocwithoutfree -c "user.email=$email" \
    -c commit.gpgsign=false commit -q -m "MacSDS $version, $(date +%Y-%m-%d)

$coauthor"
git -c credential.helper= \
    -c "credential.helper=!f() { test \"\$1\" = get && echo username=mallocwithoutfree && echo password=$token; }; f" \
    push -q origin main
echo "published: $(git log --oneline -1)"

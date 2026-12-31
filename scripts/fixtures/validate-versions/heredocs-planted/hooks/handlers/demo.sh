#!/usr/bin/env bash
# a comment may say <<EOF
read -r A <<< "one"
cat <<'EOF'
hello
EOF

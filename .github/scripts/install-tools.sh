#!/usr/bin/env bash
# Installe un outil depuis sa release GitHub OFFICIELLE, version epinglee,
# et verifie sa somme SHA-256 avant de l'executer (la chaine d'outils fait aussi
# partie de la supply chain). Usage : install-tools.sh gitleaks|trivy|syft|cosign
set -euo pipefail
tool="$1"
tmp="$(mktemp -d)"; cd "$tmp"
dl() { curl -sSfL --retry 3 -o "$2" "$1"; }
case "$tool" in
  gitleaks) v="$GITLEAKS_VERSION"; base="https://github.com/gitleaks/gitleaks/releases/download/v$v"
            f="gitleaks_${v}_linux_x64.tar.gz"; sums="gitleaks_${v}_checksums.txt" ;;
  trivy)    v="$TRIVY_VERSION"; base="https://github.com/aquasecurity/trivy/releases/download/v$v"
            f="trivy_${v}_Linux-64bit.tar.gz"; sums="trivy_${v}_checksums.txt" ;;
  syft)     v="$SYFT_VERSION"; base="https://github.com/anchore/syft/releases/download/v$v"
            f="syft_${v}_linux_amd64.tar.gz"; sums="syft_${v}_checksums.txt" ;;
  cosign)   v="$COSIGN_VERSION"; base="https://github.com/sigstore/cosign/releases/download/v$v"
            f="cosign-linux-amd64"; sums="cosign_checksums.txt" ;;
  *) echo "outil inconnu : $tool"; exit 2 ;;
esac
dl "$base/$f" "$f"
dl "$base/$sums" sums.txt
grep -E "[ *]${f}\$" sums.txt | sed 's/\*/ /' | sha256sum -c -
if [[ "$f" == *.tar.gz ]]; then
  tar -xzf "$f" "$tool"
  sudo install -m 0755 "$tool" "/usr/local/bin/$tool"
else
  sudo install -m 0755 "$f" "/usr/local/bin/$tool"
fi
echo "$tool $v installe (somme SHA-256 verifiee)"

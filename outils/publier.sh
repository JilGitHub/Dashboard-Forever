#!/bin/bash
# Appelé par .github/workflows/publier.yml. QUOI et NUMERO viennent du formulaire.
set -euo pipefail
erreur() { echo "::error::$1"; exit 1; }
dit() { echo "$1"; echo "$1" >> "$GITHUB_STEP_SUMMARY"; }
forme='^v[0-9]+\.[0-9]+\.[0-9]+$'
NUMERO=$(echo "${NUMERO:-}" | tr -d '[:space:]')
if [ -n "$NUMERO" ]; then NUMERO="v${NUMERO#v}"; [[ "$NUMERO" =~ $forme ]] || erreur "Écris un numéro comme 1.0.090, ou laisse la case vide."; fi
# tag, brouillon, identifiant, zip présent
lire() { gh api "repos/$GH_REPO/releases" --paginate --jq '.[] | [.tag_name, .draft, .id, ([.assets[] | select(.name | endswith(".zip")) | select(.state == "uploaded")] | length)] | @tsv' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+	' | sort -V || true; }
tout=$(lire)
haute=$(echo "$tout" | awk -F'\t' '$2=="false"{print $1}' | sort -V | tail -n 1)
plus_haut() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]; }

# GitHub refuse trop de demandes à la suite : une pause entre deux versions, et trois essais. Un essai raté ne laisse pas de brouillon en double.
ranger() {
  local n
  for n in 1 2 3; do
    if gh release create "$1" "$2" --draft --title "$1" --notes-file "$3" --target main > /dev/null; then sleep "${SOUFFLE:-3}"; return 0; fi
    [ "$n" = 3 ] || { echo "GitHub ne répond pas pour $1, nouvel essai dans un moment."; sleep "${REPRISE:-60}"; }
    if lire | cut -f1 | grep -qxF "$1"; then return 0; fi
  done
  return 1
}

# 1. Les versions déposées deviennent des brouillons, puis la branche s'efface.
sha=$(git ls-remote origin refs/heads/a-publier | cut -f1)
if [ -n "$sha" ]; then
  git fetch -q --depth 1 origin "$sha"
  rm -rf depot; git worktree prune; git worktree add -q --detach depot "$sha"
  for d in $(cd depot; ls -d v*/ 2>/dev/null | tr -d / | grep -E "$forme" | sort -V); do
    # Déjà publiée, ou dépassée par une version publiée et non demandée : rien à ranger.
    if echo "$tout" | cut -f1 | grep -qxF "$d"; then continue; fi
    if ! plus_haut "$d" "$haute" && [ "$d" != "$NUMERO" ]; then continue; fi
    zip="depot/$d/DashboardForever-$d.zip"; [ -f "$zip" ] && [ -f "depot/$d/notes.md" ] || erreur "Il manque le zip ou les notes de $d."
    unzip -tq "$zip" > /dev/null || erreur "Le zip de $d est abîmé."
    ranger "$d" "$zip" "depot/$d/notes.md" || erreur "GitHub refuse $d pour le moment. Relance dans dix minutes : ce qui est déjà rangé est gardé."
    dit "Brouillon rangé : $d"
  done
  # GitHub met parfois quelques secondes à montrer ce qu'il vient de recevoir.
  for essai in 1 2 3 4 5 6; do
    tout=$(lire); manque=""
    for d in $(cd depot; ls -d v*/ 2>/dev/null | tr -d / | grep -E "$forme"); do
      if plus_haut "$d" "$haute" || [ "$d" = "$NUMERO" ]; then echo "$tout" | awk -F'\t' -v t="$d" '$1==t && $4>0{ok=1} END{exit !ok}' || manque=$d; fi
    done
    [ -n "$manque" ] || break; sleep "${PAUSE:-5}"
  done
  [ -z "$manque" ] || erreur "Le brouillon de $manque n'a pas son zip. Efface ce brouillon dans Releases, puis relance. Rien n'est perdu."
  git push -q --force-with-lease="a-publier:$sha" origin :refs/heads/a-publier && dit "Branche a-publier effacée."
fi

# 2. Publier ce qui est demandé.
brouillons=$(echo "$tout" | awk -F'\t' '$2=="true" && $4>0{print $1}' | sort -V)
if [ -n "$NUMERO" ]; then tag=$NUMERO
else
  case "$QUOI" in
    Ranger*) exit 0 ;;
    *suivante) tag=""; for v in $brouillons; do if plus_haut "$v" "$haute"; then tag=$v; break; fi; done ;;
    *) tag=$(echo "$brouillons" | tail -n 1); if [ -n "$tag" ] && ! plus_haut "$tag" "$haute"; then tag=""; fi ;;
  esac
  [ -n "$tag" ] || erreur "Rien de nouveau à publier : la dernière version publiée est $haute."
fi
echo "$tout" | awk -F'\t' -v t="$tag" '$1==t && $2=="false"{ok=1} END{exit !ok}' && erreur "La version $tag est déjà publiée."
id=$(echo "$tout" | awk -F'\t' -v t="$tag" '$1==t && $2=="true" && $4>0{print $3}' | head -n 1)
[ -n "$id" ] || erreur "La version $tag n'existe pas, ni en brouillon, ni dans la branche a-publier."
# Une version plus ancienne que la dernière publiée ne prend pas sa place.
if plus_haut "$tag" "$haute"; then latest=true; else latest=false; fi
gh api -X PATCH "repos/$GH_REPO/releases/$id" -F draft=false -f make_latest="$latest" > /dev/null
dit "Version $tag publiée."

#!/usr/bin/env bash
#
# podman-prune.sh — limpeza periódica do Podman (containers parados, imagens não
# utilizadas, cache de build e, opcionalmente, volumes/redes órfãos).
#
# Pensado para rodar no crontab (rootless). Nada é removido de forma agressiva:
#
#   * containers: só remove os que NÃO estão rodando/pausados E que estão parados
#     há mais de KEEP_CONTAINERS_HOURS horas (padrão: 24h);
#   * imagens: só remove as que não são usadas por NENHUM container restante e que
#     foram criadas há mais de KEEP_IMAGES_DAYS dias (padrão: 30 dias). `podman rmi`
#     é chamado SEM -f, então imagens em uso ou com dependentes nunca são forçadas;
#   * cache de build: limpo (buildah prune);
#   * volumes e redes: NÃO são tocados por padrão (use --volumes / --networks).
#
# Uso:
#   ./podman-prune.sh                 # limpeza com os padrões acima
#   ./podman-prune.sh --dry-run -v    # mostra o que faria, sem remover nada
#   ./podman-prune.sh --keep-images-days 60 --keep-containers-hours 48
#   ./podman-prune.sh --volumes --networks
#   ./podman-prune.sh --install-cron  # adiciona a entrada no crontab (idempotente)
#
# Configurável por variável de ambiente:
#   PODMAN_BIN, BUILDAH_BIN, KEEP_CONTAINERS_HOURS, KEEP_IMAGES_DAYS,
#   PRUNE_BUILD_CACHE, PRUNE_VOLUMES, PRUNE_NETWORKS, LOG_FILE, LOG_MAX_BYTES,
#   PODMAN_TIMEOUT, CRON_SCHEDULE
#
set -uo pipefail

PROG=${0##*/}

# ---------------------------------------------------------------- configuração
PODMAN_BIN=${PODMAN_BIN:-podman}
BUILDAH_BIN=${BUILDAH_BIN:-buildah}
KEEP_CONTAINERS_HOURS=${KEEP_CONTAINERS_HOURS:-24}
KEEP_IMAGES_DAYS=${KEEP_IMAGES_DAYS:-30}
PRUNE_BUILD_CACHE=${PRUNE_BUILD_CACHE:-1}
PRUNE_VOLUMES=${PRUNE_VOLUMES:-0}
PRUNE_NETWORKS=${PRUNE_NETWORKS:-0}
LOG_MAX_BYTES=${LOG_MAX_BYTES:-5242880}                 # 5 MiB; depois rotaciona
LOG_FILE=${LOG_FILE:-${XDG_STATE_HOME:-$HOME/.local/state}/podman-prune/podman-prune.log}
CRON_SCHEDULE=${CRON_SCHEDULE:-"17 4 * * *"}
# Tempo máximo de cada chamada ao podman (segundos; 0 desativa).
# Evita que um podman travado segure o cron para sempre.
PODMAN_TIMEOUT=${PODMAN_TIMEOUT:-120}

DRY_RUN=0
VERBOSE=0
QUIET=0
INSTALL_CRON=0
DOCTOR=0
CAPTURING=0    # 1 enquanto um coletor escreve dados no stdout

# ---------------------------------------------------------------------- logging
LOG_TMP=$(mktemp "${TMPDIR:-/tmp}/podman-prune.XXXXXX") || { echo "erro: mktemp falhou" >&2; exit 1; }
ERR_TMP=$(mktemp "${TMPDIR:-/tmp}/podman-prune-err.XXXXXX") || { echo "erro: mktemp falhou" >&2; exit 1; }
OUT_TMP=$(mktemp "${TMPDIR:-/tmp}/podman-prune-out.XXXXXX") || { echo "erro: mktemp falhou" >&2; exit 1; }
FAIL_TMP=$(mktemp "${TMPDIR:-/tmp}/podman-prune-fail.XXXXXX") || { echo "erro: mktemp falhou" >&2; exit 1; }
STATUS=0
trap 'rm -f "$LOG_TMP" "$ERR_TMP" "$OUT_TMP" "$FAIL_TMP"' EXIT

# 1ª linha do stderr do último comando do podman (para diagnóstico).
podman_err() {
    local e
    e=$(head -n1 "$ERR_TMP" 2>/dev/null | cut -c1-300)
    if [[ -n $e ]]; then printf '%s' "$e"; else printf '(sem mensagem em stderr)'; fi
}

# Trecho (1 linha) do stdout do último comando do podman.
podman_out_snippet() {
    local o
    o=$(head -c 200 "$OUT_TMP" 2>/dev/null | tr -d '\n' | cut -c1-200)
    if [[ -n $o ]]; then printf '%s' "$o"; else printf '(stdout vazio)'; fi
}

emit() {   # emit <NÍVEL> <mensagem...>
    local level=$1
    shift
    local line
    line=$(printf '%s %-5s %s' "$(date '+%F %T')" "$level" "$*")
    printf '%s\n' "$line" >>"$LOG_TMP"
    # Dentro de um coletor o stdout é canal de dados: não poluir.
    if [[ $CAPTURING -eq 0 ]]; then
        if [[ $QUIET -eq 0 || $level == ERRO || $level == WARN ]]; then
            printf '%s\n' "$line"
        fi
    fi
}

info()  { emit INFO  "$@"; }
warn()  { emit WARN  "$@"; }
erro()  { emit ERRO  "$@"; STATUS=1; }
debug() { [[ $VERBOSE -eq 1 ]] && emit DEBUG "$@" || true; }

flush_log() {
    [[ -n $LOG_FILE ]] || return 0
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || return 0
    if [[ -f $LOG_FILE ]]; then
        local size
        size=$(stat -c %s "$LOG_FILE" 2>/dev/null || echo 0)
        if (( size > LOG_MAX_BYTES )); then
            mv -f "$LOG_FILE" "$LOG_FILE.1" 2>/dev/null || true
            printf '%s %-5s %s\n' "$(date '+%F %T')" "INFO" \
                "log rotacionado (anterior em $LOG_FILE.1)" >>"$LOG_TMP"
        fi
    fi
    cat "$LOG_TMP" >>"$LOG_FILE" 2>/dev/null || true
}

usage() {
    cat <<EOF
$PROG — limpeza periódica do Podman (rootless)

Uso: $PROG [opções]

Opções:
  -n, --dry-run                 mostra o que seria removido, sem remover nada
  -v, --verbose                 log detalhado das decisões
  -q, --quiet                   não escreve no stdout (só em LOG_FILE)
      --keep-containers-hours N só remove containers parados há >= N horas (padrão: $KEEP_CONTAINERS_HOURS)
      --keep-images-days N      só remove imagens não usadas com >= N dias (padrão: $KEEP_IMAGES_DAYS)
      --volumes                 também remove volumes não usados (APAGA DADOS)
      --networks                também remove redes não usadas
      --no-build-cache          não limpa o cache de build
      --log ARQUIVO             arquivo de log (padrão: $LOG_FILE)
      --timeout N               tempo máximo por chamada ao podman, em segundos (padrão: $PODMAN_TIMEOUT)
      --install-cron            adiciona a entrada no crontab (idempotente) e sai
      --doctor                  diagnostica o podman (exit codes, stderr/stdout) e sai
      --cron-schedule "EXPR"    agendamento para --install-cron (padrão: "$CRON_SCHEDULE")
  -h, --help                    esta ajuda
EOF
}

# ------------------------------------------------------------------- argumentos
while (($#)); do
    case $1 in
        -n|--dry-run)            DRY_RUN=1 ;;
        -v|--verbose)            VERBOSE=1 ;;
        -q|--quiet)              QUIET=1 ;;
        --keep-containers-hours) KEEP_CONTAINERS_HOURS=${2:?valor ausente}; shift ;;
        --keep-images-days)      KEEP_IMAGES_DAYS=${2:?valor ausente}; shift ;;
        --volumes)               PRUNE_VOLUMES=1 ;;
        --networks)              PRUNE_NETWORKS=1 ;;
        --no-build-cache)        PRUNE_BUILD_CACHE=0 ;;
        --log)                   LOG_FILE=${2:?valor ausente}; shift ;;
        --timeout)               PODMAN_TIMEOUT=${2:?valor ausente}; shift ;;
        --install-cron)          INSTALL_CRON=1 ;;
        --doctor)                DOCTOR=1 ;;
        --cron-schedule)         CRON_SCHEDULE=${2:?valor ausente}; shift ;;
        -h|--help)               usage; exit 0 ;;
        *)
            printf '%s: opção desconhecida: %s\n' "$PROG" "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

for var in KEEP_CONTAINERS_HOURS KEEP_IMAGES_DAYS LOG_MAX_BYTES PODMAN_TIMEOUT; do
    if ! [[ ${!var} =~ ^[0-9]+$ ]]; then
        printf '%s: %s precisa ser um inteiro (recebido: %s)\n' "$PROG" "$var" "${!var}" >&2
        exit 2
    fi
done

# ------------------------------------------------------------ ambiente de cron
# O cron não herda XDG_RUNTIME_DIR; sem ele o podman rootless falha ao criar
# /run/user/<uid>/libpod ("read-only file system" / "permission denied").
ensure_runtime_dir() {
    local uid base
    uid=$(id -u)
    base=/run/user/$uid
    if [[ -n ${XDG_RUNTIME_DIR:-} && -d $XDG_RUNTIME_DIR && -w $XDG_RUNTIME_DIR ]]; then
        return 0
    fi
    if [[ -d $base && -w $base ]]; then
        export XDG_RUNTIME_DIR=$base
    else
        base=${TMPDIR:-/tmp}/podman-runtime-$uid
        mkdir -p "$base" && chmod 700 "$base"
        export XDG_RUNTIME_DIR=$base
    fi
    export PATH=${PATH:-/usr/local/bin:/usr/bin:/bin}
}

# ------------------------------------------------------------------ utilidades
need_cmd() {
    type -P "$1" >/dev/null 2>&1 || command -v "$1" >/dev/null 2>&1 || { erro "comando não encontrado: $1"; return 1; }
}

# Caminho real do binário (ignora funções/aliases com o mesmo nome).
podman_bin_path() { type -P "$PODMAN_BIN" 2>/dev/null || printf '%s' "$PODMAN_BIN"; }

podman() {                              # wrapper: timeout + permite testar com stub
    local bin
    bin=$(podman_bin_path)
    if [[ $PODMAN_TIMEOUT =~ ^[0-9]+$ ]] && ((PODMAN_TIMEOUT > 0)) && command -v timeout >/dev/null 2>&1; then
        timeout -k 5 "$PODMAN_TIMEOUT" "$bin" "$@"
    else
        "$bin" "$@"
    fi
}

# Traduz um exit code para texto legível (139 -> "morto por SIGSEGV", etc.).
describe_rc() {
    local rc=$1 sig name
    case $rc in
        124) printf 'exit 124 (timeout: o podman não respondeu em %ss)' "${PODMAN_TIMEOUT:-120}"; return ;;
        137) printf 'exit 137 (morto à força após timeout de %ss)' "${PODMAN_TIMEOUT:-120}"; return ;;
    esac
    if ((rc > 128)); then
        sig=$((rc - 128))
        name=$(kill -l "$sig" 2>/dev/null) || name="sinal $sig"
        printf 'exit %s (morto por %s)' "$rc" "$name"
    else
        printf 'exit %s' "$rc"
    fi
}

norm_id() { local id=${1#sha256:}; printf '%s' "$id"; }

within_prefix() {   # true se os ids (sem sha256:) compartilham os 12 primeiros chars
    local a b
    a=$(norm_id "$1"); b=$(norm_id "$2")
    [[ ${a:0:12} == "${b:0:12}" ]]
}

human() {
    local b=${1:-0}
    awk -v b="$b" 'BEGIN{
        split("B KiB MiB GiB TiB",u," ");
        i=1; while (b>=1024 && i<5){b/=1024;i++}
        printf (i==1 ? "%d %s" : "%.1f %s"), b, u[i]
    }'
}

# Executa 'podman <args...>' esperando um JSON array no stdout.
# Em sucesso: ecoa o JSON. Em falha: registra exit code + stderr + trecho do
# stdout (o que o podman imprimiu em qualquer um dos canais) e retorna 1.
podman_json() {
    local what=$1
    shift
    local rc=0 detail
    : >"$ERR_TMP"
    : >"$OUT_TMP"
    : >"$FAIL_TMP"
    podman "$@" >"$OUT_TMP" 2>"$ERR_TMP"
    rc=$?
    if ((rc != 0)); then
        detail="podman $* → $(describe_rc "$rc"); stderr: $(podman_err); stdout: $(podman_out_snippet)"
        printf '%s\n' "$detail" >"$FAIL_TMP"
        erro "$what: $detail"
        return 1
    fi
    if ! jq -e 'type == "array"' >/dev/null 2>"$ERR_TMP" <"$OUT_TMP"; then
        detail="podman $* → saída não é JSON válido; stdout: $(podman_out_snippet); jq: $(podman_err)"
        printf '%s\n' "$detail" >"$FAIL_TMP"
        erro "$what: $detail"
        return 1
    fi
    cat "$OUT_TMP"
}

# ------------------------------------------------------------- instalação cron
install_cron() {
    local script_path logdir entry current
    script_path=$(readlink -f "$0")
    logdir=$(dirname "$LOG_FILE")
    need_cmd crontab || return 1
    current=$(crontab -l 2>/dev/null || true)

    if grep -Fq "$script_path" <<<"$current"; then
        info "crontab já contém entrada para $script_path — nada a fazer"
        flush_log
        return 0
    fi

    mkdir -p "$logdir" 2>/dev/null || true
    entry="$CRON_SCHEDULE $script_path --quiet >>$logdir/cron.err 2>&1"
    {
        if [[ -n $current ]]; then printf '%s\n' "$current" | sed -e '/^[[:space:]]*$/d'; fi
        printf '%s\n' "$entry"
    } | crontab - || { erro "falha ao gravar o crontab"; flush_log; return 1; }

    info "entrada adicionada ao crontab: $entry"
    flush_log
    return 0
}

# =============================================================== 1. containers
# Coletor: 1ª linha "#TOTAL <n>" (quantos containers existem) e depois TSV
# (id_completo, nome, estado, horas_parado, image_id) dos candidatos.
# Só entram containers que NÃO estão rodando/pausados.
container_candidates_tsv() {
    local json now
    json=$(podman_json "containers" ps -a --format json) || return 1
    printf '#TOTAL\t%s\n' "$(jq 'length' <<<"$json")"

    now=$(date +%s)
    jq -r --argjson now "$now" --argjson hours "$KEEP_CONTAINERS_HOURS" '
        .[]?
        | (.State // .state // "" | ascii_downcase) as $state
        | select(["exited","created","stopped","dead","configured"] | index($state))
        | (.StartedAt // .startedAt // 0 | tonumber? // 0) as $started
        | (.Created   // .created   // 0 | tonumber? // 0) as $created
        | (if $started > 0 then $started else $created end) as $ref
        | select($now - $ref >= $hours * 3600)
        | [ (.Id // .id // ""),
            (((.Names // .names // []) | .[0]) // "-"),
            $state,
            ((($now - $ref) / 3600) | floor | tostring),
            (.ImageID // .imageID // .imageId // "") ]
        | @tsv
    ' <<<"$json" 2>"$ERR_TMP" || {
        erro "containers: falha ao processar o JSON do podman: $(podman_err)"
        return 1
    }
}

# Extrai o total do cabeçalho "#TOTAL <n>"; ecoa o número (0 se ausente).
tsv_header_total() {
    local first=${1%%$'\n'*}
    if [[ $first == '#TOTAL'* ]]; then
        printf '%s' "$(cut -f2 <<<"$first")"
    else
        printf '0'
    fi
}

# Remove a linha de cabeçalho "#TOTAL ..." de um bloco TSV.
# Se houver APENAS o cabeçalho (nenhum candidato), não imprime nada.
tsv_strip_header() {
    local data=$1
    if [[ $data != '#TOTAL'* ]]; then
        printf '%s\n' "$data"
        return 0
    fi
    if [[ $data == *$'\n'* ]]; then
        printf '%s\n' "${data#*$'\n'}"
    fi
}

prune_containers() {
    local total=0 out id name state ageh _img removed=0 kept=0 row data rc=0 stripped
    local -a rows=()
    data=$(CAPTURING=1; container_candidates_tsv) || rc=$?
    if ((rc != 0)); then
        erro "containers: falha ao consultar o podman — nada foi removido"
        return 1
    fi
    total=$(tsv_header_total "$data")
    [[ $total =~ ^[0-9]+$ ]] || total=0
    stripped=$(tsv_strip_header "$data")
    [[ -n $stripped ]] && mapfile -t rows <<<"$stripped"

    if ((${#rows[@]} == 0)); then
        info "containers: nada a remover (${total} existente(s), ativos ou parados há menos de ${KEEP_CONTAINERS_HOURS}h)"
        return 0
    fi

    for row in "${rows[@]}"; do
        [[ -n $row && $row != '#TOTAL'* ]] || continue
        IFS=$'\t' read -r id name state ageh _img <<<"$row"
        if [[ $DRY_RUN -eq 1 ]]; then
            info "containers: [dry-run] removeria ${id:0:12} ($name, $state, parado há ${ageh}h)"
            continue
        fi
        if out=$(podman rm "$id" 2>&1); then
            info "containers: removido ${id:0:12} ($name, $state, parado há ${ageh}h)"
            removed=$((removed + 1))
        else
            warn "containers: falha ao remover ${id:0:12} ($name): $(head -n1 <<<"$out")"
        fi
    done
    kept=$((total - ${#rows[@]}))
    ((kept < 0)) && kept=0
    info "containers: ${removed} removido(s), ${kept} mantido(s) de ${total}"
}

# =================================================================== 2. imagens
# Coletor: imprime TSV (id, tags, bytes, dias) das imagens candidatas.
image_candidates_tsv() {
    local images_json used_json now crows_row
    images_json=$(podman_json "imagens" images --format json) || return 1
    used_json=$(podman_json "containers (em uso por imagens)" ps -a --format json) || return 1

    # Containers que serão removidos deixam de "segurar" suas imagens — inclusive
    # em --dry-run, para que a previsão case com o resultado real.
    local -a removing_image_ids=()
    local -a crows=()
    local crows_out rc=0
    # O status do coletor importa: sem a lista de containers não há como saber o
    # que está em uso, e remover às cegas seria perigoso.
    crows_out=$(CAPTURING=1; container_candidates_tsv) || rc=$?
    if ((rc != 0)); then
        erro "falha ao listar containers — abortando a limpeza de imagens"
        return 1
    fi
    [[ -n $crows_out ]] && mapfile -t crows <<<"$(tsv_strip_header "$crows_out")"
    for crows_row in "${crows[@]}"; do
        [[ -n $crows_row && $crows_row != '#TOTAL'* ]] && removing_image_ids+=("$(cut -f5 <<<"$crows_row")")
    done

    local -a used_ids=()
    mapfile -t used_ids < <(jq -r '.[]? | (.ImageID // .imageID // .imageId // empty)' <<<"$used_json" | sort -u)

    if ((${#removing_image_ids[@]} > 0)); then
        local -a filtered=()
        local u r keep
        for u in "${used_ids[@]}"; do
            keep=1
            for r in "${removing_image_ids[@]}"; do
                [[ -n $r ]] || continue
                if within_prefix "$u" "$r"; then keep=0; break; fi
            done
            ((keep)) && filtered+=("$u")
        done
        used_ids=("${filtered[@]:-}")
    fi
    debug "imagens ainda em uso: ${#used_ids[@]}"

    now=$(date +%s)
    printf '#TOTAL\t%s\n' "$(jq 'length' <<<"$images_json")"
    local -a rows=()
    mapfile -t rows < <(jq -r --argjson now "$now" --argjson days "$KEEP_IMAGES_DAYS" '
        .[]?
        | (.Created // .created // 0 | tonumber? // 0) as $created
        | select($created > 0 and ($now - $created) >= $days * 86400)
        | [ (.Id // .id // ""),
            (((.RepoTags // .repoTags // []) | if length == 0 then "<none>" else join(",") end)),
            (.Size // .size // 0 | tonumber? // 0 | tostring),
            ((($now - $created) / 86400) | floor | tostring) ]
        | @tsv
    ' <<<"$images_json")

    local row id u used
    for row in "${rows[@]}"; do
        [[ -n $row && $row != '#TOTAL'* ]] || continue
        id=$(cut -f1 <<<"$row")
        used=0
        for u in "${used_ids[@]}"; do
            [[ -n $u ]] || continue
            if within_prefix "$u" "$id"; then used=1; break; fi
        done
        if ((used)); then
            debug "imagem: mantida (em uso) ${id:7:12}"
            continue
        fi
        printf '%s\n' "$row"
    done
}

prune_images() {
    local total=0 out id tags size ageh removed=0 freed=0 kept=0 row data rc=0 stripped
    local -a rows=()
    data=$(CAPTURING=1; image_candidates_tsv) || rc=$?
    if ((rc != 0)); then
        erro "imagens: falha ao consultar o podman — nada foi removido"
        return 1
    fi
    total=$(tsv_header_total "$data")
    [[ $total =~ ^[0-9]+$ ]] || total=0
    stripped=$(tsv_strip_header "$data")
    [[ -n $stripped ]] && mapfile -t rows <<<"$stripped"

    if ((${#rows[@]} == 0)); then
        info "imagens: nada a remover (${total} existente(s), todas em uso ou com menos de ${KEEP_IMAGES_DAYS}d)"
        return 0
    fi

    for row in "${rows[@]}"; do
        [[ -n $row && $row != '#TOTAL'* ]] || continue
        IFS=$'\t' read -r id tags size ageh <<<"$row"
        if [[ $DRY_RUN -eq 1 ]]; then
            info "imagens: [dry-run] removeria ${id:7:12} $tags ($(human "$size"), ${ageh}d)"
            freed=$((freed + size))
            continue
        fi
        # rmi SEM -f: se tiver filhos/containers o podman recusa e a imagem fica
        if out=$(podman rmi "$id" 2>&1); then
            info "imagens: removida ${id:7:12} $tags ($(human "$size"), ${ageh}d)"
            removed=$((removed + 1))
            freed=$((freed + size))
        else
            debug "imagens: mantida ${id:7:12} $tags — podman: $out"
            warn "imagens: ${id:7:12} $tags não removida: $(head -n1 <<<"$out")"
        fi
    done
    info "imagens: ${removed} removida(s) de ${total}, ~$(human "$freed") liberados (estimativa)"
}

# ============================================================== 3. cache de build
prune_build_cache() {
    [[ $PRUNE_BUILD_CACHE -eq 1 ]] || { info "cache de build: desabilitado"; return 0; }

    if [[ $DRY_RUN -eq 1 ]]; then
        info "cache de build: [dry-run] rodaria buildah prune"
        return 0
    fi

    local out
    if command -v "$BUILDAH_BIN" >/dev/null 2>&1 && out=$("$BUILDAH_BIN" prune -f 2>&1); then
        info "cache de build: limpo via buildah prune${out:+ — $(head -n1 <<<"$out")}"
    elif out=$(podman system prune -f --build-cache 2>&1); then
        info "cache de build: limpo via podman system prune --build-cache"
    else
        warn "cache de build: não foi possível limpar: $(head -n1 <<<"$out")"
    fi
}

# ================================================== 4. volumes e redes (opt-in)
prune_volumes() {
    [[ $PRUNE_VOLUMES -eq 1 ]] || return 0
    local json n out
    json=$(podman_json "volumes" volume ls --format json) || return 0
    n=$(jq 'length' <<<"$json")
    ((n == 0)) && { info "volumes: nenhum volume existente"; return 0; }

    if [[ $DRY_RUN -eq 1 ]]; then
        info "volumes: [dry-run] removeria os volumes não usados ($n volume(s) existentes)"
        return 0
    fi
    if out=$(podman volume prune -f 2>&1); then
        info "volumes: não usados removidos${out:+ ($(head -n1 <<<"$out"))}"
    else
        warn "volumes: falha ao remover: $(head -n1 <<<"$out")"
    fi
}

prune_networks() {
    [[ $PRUNE_NETWORKS -eq 1 ]] || return 0
    if [[ $DRY_RUN -eq 1 ]]; then
        info "redes: [dry-run] removeria as redes não usadas"
        return 0
    fi
    local out
    if out=$(podman network prune -f 2>&1); then
        info "redes: não usadas removidas${out:+ ($(head -n1 <<<"$out"))}"
    else
        warn "redes: falha ao remover: $(head -n1 <<<"$out")"
    fi
}

# ====================================================================== doctor
# Diagnóstico: mostra o que cada comando do podman responde (exit code, stderr,
# trecho do stdout) e o ambiente relevante. Não remove nada.
doctor() {
    local rc out line

    ensure_runtime_dir
    printf '%-46s %s\n' "script:" "$(readlink -f "$0")"
    printf '%-46s %s\n' "podman (PODMAN_BIN):" "$(podman_bin_path) $( [[ -x $(podman_bin_path) ]] || echo '(NÃO ENCONTRADO)')"
    printf '%-46s %s\n' "jq:" "$(command -v jq 2>/dev/null || echo 'NÃO ENCONTRADO') $(jq --version 2>/dev/null)"
    printf '%-46s %s\n' "uid/gid:" "$(id -u)/$(id -g)"
    printf '%-46s %s\n' "XDG_RUNTIME_DIR:" "${XDG_RUNTIME_DIR:-<vazio>} (gravável: $([[ -w ${XDG_RUNTIME_DIR:-/nonexistent} ]] && echo SIM || echo NÃO))"
    printf '%-46s %s\n' "TMPDIR:" "${TMPDIR:-<vazio>} (gravável: $([[ -w ${TMPDIR:-/tmp} ]] && echo SIM || echo NÃO))"
    printf '%-46s %s\n' "log:" "$LOG_FILE"

    # Estado do 'podman info' e dos comandos que o script usa de verdade.
    local -a checks=(
        "info"
        "ps -a --format json"
        "images --format json"
        "system df"
    )
    local c
    for c in "${checks[@]}"; do
        : >"$ERR_TMP"
        : >"$OUT_TMP"
        # shellcheck disable=SC2086
        podman $c >"$OUT_TMP" 2>"$ERR_TMP"
        rc=$?
        printf '%-46s %s\n' "podman $c" "$(describe_rc "$rc")"
        if [[ -s $ERR_TMP ]]; then
            head -n3 "$ERR_TMP" | while IFS= read -r line; do printf '    stderr: %s\n' "${line:0:200}"; done
        fi
        if [[ -s $OUT_TMP ]]; then
            printf '    stdout: %s\n' "$(head -c 160 "$OUT_TMP" | tr -d '\n')"
        else
            printf '    stdout: (vazio)\n'
        fi
    done

    if [[ ! -w /run/user/$(id -u) ]]; then
        printf '\n%s\n' "ATENÇÃO: /run/user/$(id -u) não é gravável — o podman rootless precisa"
        printf '%s\n'   "criar /run/user/$(id -u)/libpod e vai falhar (comum em containers/sandboxes)."
    fi
    return 0
}

# ======================================================================== main
main() {
    if [[ $DOCTOR -eq 1 ]]; then
        doctor
        exit $?
    fi

    if [[ $INSTALL_CRON -eq 1 ]]; then
        install_cron
        exit $?
    fi

    ensure_runtime_dir
    need_cmd "$PODMAN_BIN" || { flush_log; exit 1; }
    need_cmd jq || { erro "jq não encontrado (necessário para ler o JSON do podman)"; flush_log; exit 1; }

    local lock="${XDG_RUNTIME_DIR:-/tmp}/podman-prune.lock"
    exec 9>"$lock" 2>/dev/null || { erro "não foi possível abrir o lock $lock"; flush_log; exit 1; }
    if ! flock -n 9; then
        info "outra execução do $PROG está em andamento — saindo"
        flush_log
        exit 0
    fi

    info "===== início da limpeza do podman ====="
    info "política: containers parados há >= ${KEEP_CONTAINERS_HOURS}h; imagens não usadas com >= ${KEEP_IMAGES_DAYS}d; volumes=${PRUNE_VOLUMES}; redes=${PRUNE_NETWORKS}$([[ $DRY_RUN -eq 1 ]] && printf '; DRY-RUN')"

    # Sem a lista de containers não há como saber o que está em uso: aborta tudo.
    if ! prune_containers; then
        podman_unusable_hint
        info "===== fim (sem alterações) ====="
        flush_log
        exit 2
    fi
    if ! prune_images; then
        podman_unusable_hint
        info "===== fim (containers já processados, imagens intocadas) ====="
        flush_log
        exit 2
    fi
    prune_build_cache
    prune_volumes
    prune_networks

    info "podman system df após a limpeza:"
    local df_out
    if df_out=$(podman system df 2>/dev/null); then
        while IFS= read -r l; do info "  $l"; done <<<"$df_out"
    else
        info "  (indisponível)"
    fi

    info "===== fim da limpeza do podman ====="
    flush_log
    exit $STATUS
}

# Diagnóstico quando o podman nem responde — cobre o caso clássico de /run read-only.
podman_unusable_hint() {
    local detail=""
    [[ -s $FAIL_TMP ]] && detail=$(head -n1 "$FAIL_TMP")

    if [[ -n $detail ]]; then
        erro "detalhe: $detail"
    else
        erro "o podman falhou sem deixar mensagem utilizável."
    fi

    if grep -qE 'morto por [A-Z]+' "$FAIL_TMP" 2>/dev/null; then
        erro "o binário do podman está CRASHANDO (não é problema do script nem dos dados)."
        erro "  confirme com: podman ps; echo \"exit=\$?\"  — se repetir o crash, reinstale/atualize o podman."
    fi
    if grep -qE 'read-only file system' "$FAIL_TMP" 2>/dev/null; then
        erro "causa provável: /run/user/$(id -u) está read-only; o podman precisa criar /run/user/$(id -u)/libpod."
        erro "  (típico de containers/sandboxes) — teste 'podman ps' fora desse ambiente."
    fi
    erro "nada foi removido (falha segura). Rode '$PROG --doctor' para o diagnóstico completo."
}

main "$@"

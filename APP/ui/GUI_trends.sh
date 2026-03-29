#!/bin/bash
# shellcheck disable=SC2154

#################################################################################
#   description:    - generates the trends page for the GUI                     #
#   path:           /usr/syno/synoman/webman/3rdparty/synOCR/GUI_trends.sh      #
#################################################################################

dbPath="./etc/synOCR.sqlite"
trend_profile_selected="${trend_profile}"
trend_action_message=""
trend_action_class="text-success"
trend_added_term_norm=""
trend_partial_section="${trend_partial}"
trend_ajax="${trend_ajax}"
trend_action_result=""
trend_offset_section="${trend_offset}"
trend_limit_section="${trend_limit}"

html_escape() {
    printf '%s' "$1" | sed \
        -e 's/&/\&amp;/g' \
        -e 's/</\&lt;/g' \
        -e 's/>/\&gt;/g' \
        -e 's/"/\&quot;/g' \
        -e "s/'/\&#39;/g"
}

sqlite_escape() {
    printf '%s' "$1" | sed "s/'/''/g"
}

normalize_term() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -e 's/[[:space:]]\+/ /g;s/^ //;s/ $//'
}

is_term_in_taglist() {
    local needle_norm="$1"
    local taglist_raw="$2"
    local existing_tag
    while IFS= read -r existing_tag ; do
        existing_tag=$(printf '%s' "${existing_tag}" | sed -e 's/[[:space:]]\+/ /g;s/^ //;s/ $//')
        [ -z "${existing_tag}" ] && continue
        if [ "$(normalize_term "${existing_tag}")" = "${needle_norm}" ]; then
            return 0
        fi
    done <<< "$(printf '%s' "${taglist_raw}" | tr ';' '\n')"
    return 1
}

render_method_partial() {
    local sql_profile_filter_local="$1"
    local row_count=0

    echo '<div id="trend-partial-method">'
    echo '<div class="table-responsive">'
    echo '<table class="table table-sm table-hover">'
    echo '<thead><tr><th>Methode</th><th>Begriff</th><th>Dokumente</th><th>Treffer</th><th>Gesamt-Score</th><th>Avg-Score</th></tr></thead><tbody>'

    while IFS=$'\t' read -r method term docs hits total_score avg_score ; do
        [ -z "${method}" ] && continue
        row_count=$((row_count+1))
        method_e=$(html_escape "${method}")
        term_e=$(html_escape "${term}")
        echo '<tr><td>'"${method_e}"'</td><td>'"${term_e}"'</td><td>'"${docs}"'</td><td>'"${hits}"'</td><td>'"${total_score}"'</td><td>'"${avg_score}"'</td></tr>'
    done <<< "$(sqlite3 -separator $'\t' "${dbPath}" "
        SELECT i.method,
               i.term,
               COUNT(DISTINCT r.run_id) AS docs,
               COUNT(*) AS hits,
               ROUND(SUM(i.score), 4) AS total_score,
               ROUND(AVG(i.score), 4) AS avg_score
          FROM keyword_trend_items i
          JOIN keyword_trend_runs r ON r.run_id=i.run_id
         WHERE 1=1 ${sql_profile_filter_local}
      GROUP BY i.method, i.term
      ORDER BY docs DESC, hits DESC, total_score DESC, i.term ASC
         LIMIT 250;
    " 2>/dev/null)"

    if [ "${row_count}" -eq 0 ]; then
        echo '<tr><td colspan="6" class="text-muted">Noch keine Trenddaten fuer diese Auswahl vorhanden.</td></tr>'
    fi

    echo '</tbody></table></div>'
    echo '</div>'
}

render_term_partial() {
    local sql_profile_filter_local="$1"
    local selected_profile_taglist_local="$2"
    local selected_profile_local="$3"
    local added_term_norm_local="$4"
    local offset_local="$5"
    local limit_local="$6"
    local row_count=0
    local total_terms=0
    local effective_total=0
    local next_offset=0
    local has_more=0

    if [[ ! "${offset_local}" =~ ^[0-9]+$ ]]; then
        offset_local=0
    fi
    if [[ ! "${limit_local}" =~ ^[0-9]+$ ]]; then
        limit_local=50
    fi
    if [ "${limit_local}" -lt 1 ]; then
        limit_local=50
    fi
    if [ "${limit_local}" -gt 50 ]; then
        limit_local=50
    fi

    echo '<div id="trend-partial-term">'
    echo '<div class="table-responsive">'
    echo '<table class="table table-sm table-hover">'
    echo '<thead><tr><th>Begriff</th><th>Dokumente</th><th>Treffer</th><th>Methoden</th><th>Gesamt-Score</th><th>Tag</th></tr></thead><tbody>'

    while IFS=$'\t' read -r term docs hits method_count total_score ; do
        [ -z "${term}" ] && continue
        row_count=$((row_count+1))

        term_e=$(html_escape "${term}")
        term_norm=$(normalize_term "${term}")

        if [[ "${selected_profile_local}" == "all" ]]; then
            add_tag_button='<button type="button" class="btn btn-sm btn-secondary" disabled>Profil waehlen</button>'
        elif [ "${term_norm}" = "${added_term_norm_local}" ]; then
            add_tag_button='<button type="button" class="btn btn-sm btn-success" disabled>Uebernommen</button>'
        elif is_term_in_taglist "${term_norm}" "${selected_profile_taglist_local}"; then
            add_tag_button='<button type="button" class="btn btn-sm btn-secondary" disabled>Vorhanden</button>'
        else
            term_attr=$(html_escape "${term}")
            add_tag_button='<button type="button" class="btn btn-sm btn-primary trend-add-tag-btn" data-profile="'"${selected_profile_local}"'" data-term="'"${term_attr}"'">Uebernehmen</button>'
        fi

        echo '<tr><td>'"${term_e}"'</td><td>'"${docs}"'</td><td>'"${hits}"'</td><td>'"${method_count}"'</td><td>'"${total_score}"'</td><td>'"${add_tag_button}"'</td></tr>'
    done <<< "$(sqlite3 -separator $'\t' "${dbPath}" "
        SELECT i.term,
               COUNT(DISTINCT r.run_id) AS docs,
               COUNT(*) AS hits,
               COUNT(DISTINCT i.method) AS method_count,
               ROUND(SUM(i.score), 4) AS total_score
          FROM keyword_trend_items i
          JOIN keyword_trend_runs r ON r.run_id=i.run_id
         WHERE 1=1 ${sql_profile_filter_local}
      GROUP BY i.term
      ORDER BY docs DESC, hits DESC, total_score DESC, i.term ASC
         LIMIT ${limit_local} OFFSET ${offset_local};
    " 2>/dev/null)"

    total_terms=$(sqlite3 "${dbPath}" "
        SELECT COUNT(*)
          FROM (
                SELECT i.term
                  FROM keyword_trend_items i
                  JOIN keyword_trend_runs r ON r.run_id=i.run_id
                 WHERE 1=1 ${sql_profile_filter_local}
              GROUP BY i.term
               );
    " 2>/dev/null)
    [ -z "${total_terms}" ] && total_terms=0

    if [ "${total_terms}" -gt 100 ]; then
        effective_total=100
    else
        effective_total="${total_terms}"
    fi
    next_offset=$((offset_local + row_count))
    if [ "${next_offset}" -lt "${effective_total}" ]; then
        has_more=1
    fi

    if [ "${row_count}" -eq 0 ]; then
        echo '<tr><td colspan="6" class="text-muted">Noch keine Trenddaten fuer diese Auswahl vorhanden.</td></tr>'
    fi

    echo '</tbody></table></div>'
    echo '<div class="trend-term-meta d-none" data-next-offset="'"${next_offset}"'" data-has-more="'"${has_more}"'" data-effective-total="'"${effective_total}"'"></div>'
    echo '</div>'
}

render_recent_partial() {
    local sql_profile_filter_local="$1"
    local row_count=0

    echo '<div id="trend-partial-recent">'
    echo '<div class="table-responsive">'
    echo '<table class="table table-sm table-hover">'
    echo '<thead><tr><th>Zeit</th><th>Profil</th><th>Input</th><th>Output</th><th>Tokens</th><th>Unique</th></tr></thead><tbody>'

    while IFS=$'\t' read -r ts profile_name input_name output_name token_count unique_count ; do
        [ -z "${ts}" ] && continue
        row_count=$((row_count+1))
        ts_e=$(html_escape "${ts}")
        profile_e=$(html_escape "${profile_name}")
        input_e=$(html_escape "${input_name}")
        output_e=$(html_escape "${output_name}")
        echo '<tr><td>'"${ts_e}"'</td><td>'"${profile_e}"'</td><td>'"${input_e}"'</td><td>'"${output_e}"'</td><td>'"${token_count}"'</td><td>'"${unique_count}"'</td></tr>'
    done <<< "$(sqlite3 -separator $'\t' "${dbPath}" "
        SELECT r.timestamp,
               COALESCE(r.profile, ''),
               COALESCE(r.input_filename, ''),
               COALESCE(r.output_filename, ''),
               COALESCE(r.token_count, 0),
               COALESCE(r.unique_token_count, 0)
          FROM keyword_trend_runs r
         WHERE 1=1 ${sql_profile_filter_local}
      ORDER BY r.run_id DESC
         LIMIT 100;
    " 2>/dev/null)"

    if [ "${row_count}" -eq 0 ]; then
        echo '<tr><td colspan="6" class="text-muted">Noch keine Trenddaten fuer diese Auswahl vorhanden.</td></tr>'
    fi

    echo '</tbody></table></div>'
    echo '</div>'
}

trend_label="${lang_page5:-Trends}"

if [[ ! "${trend_profile_selected}" =~ ^[0-9]+$ ]]; then
    trend_profile_selected="all"
fi

if [[ "${page}" == "trends-add-tag" ]]; then
    trend_term_clean=$(printf '%s' "${trend_add_term}" | tr -d '\r\n\t' | sed -e 's/;/ /g;s/[[:space:]]\+/ /g;s/^ //;s/ $//')
    if [[ "${trend_profile_selected}" == "all" ]]; then
        trend_action_message="Bitte zuerst ein konkretes Profil waehlen (nicht 'Alle Profile')."
        trend_action_class="synocr-text-red"
        trend_action_result="invalid_profile"
    elif [ -z "${trend_term_clean}" ]; then
        trend_action_message="Kein gueltiges Schlagwort uebergeben."
        trend_action_class="synocr-text-red"
        trend_action_result="invalid_term"
    else
        current_taglist=$(sqlite3 "${dbPath}" "SELECT COALESCE(taglist,'') FROM config WHERE profile_ID='${trend_profile_selected}' LIMIT 1;" 2>/dev/null)
        trend_term_norm=$(normalize_term "${trend_term_clean}")

        if is_term_in_taglist "${trend_term_norm}" "${current_taglist}"; then
            trend_action_message="Tag bereits vorhanden: ${trend_term_clean}"
            trend_action_class="text-secondary"
            trend_action_result="exists"
        else
            if [ -z "${current_taglist}" ]; then
                new_taglist="${trend_term_clean}"
            else
                new_taglist="${current_taglist%;};${trend_term_clean}"
            fi

            sqlite_update_log=$(sqlite3 "${dbPath}" "PRAGMA busy_timeout=2000; UPDATE config SET taglist='$(sqlite_escape "${new_taglist}")' WHERE profile_ID='${trend_profile_selected}';" 2>&1)
            if [ $? -eq 0 ]; then
                trend_action_message="Tag uebernommen: ${trend_term_clean}"
                trend_action_class="text-success"
                trend_added_term_norm="${trend_term_norm}"
                trend_action_result="ok"
            else
                trend_action_message="Konnte Tag nicht speichern: ${sqlite_update_log}"
                trend_action_class="synocr-text-red"
                trend_action_result="error"
            fi
        fi
    fi
fi

if [[ "${trend_ajax}" == "1" && "${page}" == "trends-add-tag" ]]; then
    echo "__SYNOCR_AJAX_RESULT__:${trend_action_result:-error}__"
    exit 0
fi

sql_profile_filter=""
if [[ "${trend_profile_selected}" != "all" ]]; then
    sql_profile_filter=" AND r.profile_id='${trend_profile_selected}'"
fi

selected_profile_taglist=""
if [[ "${trend_profile_selected}" != "all" ]]; then
    selected_profile_taglist=$(sqlite3 "${dbPath}" "SELECT COALESCE(taglist,'') FROM config WHERE profile_ID='${trend_profile_selected}' LIMIT 1;" 2>/dev/null)
fi

if [[ ! "${trend_offset_section}" =~ ^[0-9]+$ ]]; then
    trend_offset_section=0
fi
if [[ ! "${trend_limit_section}" =~ ^[0-9]+$ ]]; then
    trend_limit_section=50
fi

if [ "$(sqlite3 "${dbPath}" "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='keyword_trend_runs';" 2>/dev/null)" -eq 0 ]; then
    echo '<p class="mt-4 synocr-text-red">Trend-Tabellen wurden noch nicht angelegt. Bitte synOCR einmal neu starten.</p>'
    exit 0
fi

# Partial mode for lazy loading: only render requested section.
if [[ "${trend_partial_section}" == "method" ]]; then
    render_method_partial "${sql_profile_filter}"
    exit 0
fi
if [[ "${trend_partial_section}" == "term" ]]; then
    render_term_partial "${sql_profile_filter}" "${selected_profile_taglist}" "${trend_profile_selected}" "${trend_added_term_norm}" "${trend_offset_section}" "${trend_limit_section}"
    exit 0
fi
if [[ "${trend_partial_section}" == "recent" ]]; then
    render_recent_partial "${sql_profile_filter}"
    exit 0
fi

run_count=$(sqlite3 "${dbPath}" "SELECT COUNT(*) FROM keyword_trend_runs r WHERE 1=1 ${sql_profile_filter};" 2>/dev/null)
item_count=$(sqlite3 "${dbPath}" "SELECT COUNT(*) FROM keyword_trend_items i JOIN keyword_trend_runs r ON r.run_id=i.run_id WHERE 1=1 ${sql_profile_filter};" 2>/dev/null)
[ -z "${run_count}" ] && run_count=0
[ -z "${item_count}" ] && item_count=0

echo '
<h2 class="synocr-text-blue mt-3">synOCR '"${trend_label}"'</h2>
<p>&nbsp;</p>'

if [ -n "${trend_action_message}" ]; then
    echo '<p class="'"${trend_action_class}"'"><b>'"$(html_escape "${trend_action_message}")"'</b></p>'
fi

echo '
<div class="accordion" id="Accordion-TrendFilter">
    <div class="accordion-item border-start-0 border-end-0" style="border-style: dashed none dashed none; size: 1px;">
        <h2 class="accordion-header" id="Heading-TrendFilter">
            <button class="accordion-button bg-white synocr-accordion-glow-off" type="button" data-bs-toggle="collapse" data-bs-target="#Collapse-TrendFilter" aria-expanded="true" aria-controls="Collapse-TrendFilter">
                <span class="synocr-text-blue">Filter</span>
            </button>
        </h2>
        <div id="Collapse-TrendFilter" class="accordion-collapse collapse show border-white" aria-labelledby="Heading-TrendFilter" data-bs-parent="#Accordion-TrendFilter">
            <div class="accordion-body">'

echo '<div class="row g-2 align-items-end">'
echo '<div class="col-md-8">'
echo '<label for="trend_profile" class="form-label">Profil</label>'
echo '<select id="trend_profile" name="trend_profile" class="form-select">'

if [[ "${trend_profile_selected}" == "all" ]]; then
    echo '<option value="all" selected>Alle Profile</option>'
else
    echo '<option value="all">Alle Profile</option>'
fi

while IFS=$'\t' read -r profile_id profile_name ; do
    [ -z "${profile_id}" ] && continue
    profile_name_escaped=$(html_escape "${profile_name}")
    if [[ "${trend_profile_selected}" == "${profile_id}" ]]; then
        echo '<option value="'"${profile_id}"'" selected>'"${profile_name_escaped}"' ('"${profile_id}"')</option>'
    else
        echo '<option value="'"${profile_id}"'">'"${profile_name_escaped}"' ('"${profile_id}"')</option>'
    fi
done <<< "$(sqlite3 -separator $'\t' "${dbPath}" "SELECT profile_ID, profile FROM config ORDER BY profile COLLATE NOCASE;" 2>/dev/null)"

echo '</select>'
echo '</div>'
echo '<div class="col-md-4">'
echo '<button name="page" value="trends" class="btn btn-primary w-100" style="background-color: #0086E5;">Anzeigen</button>'
echo '</div>'
echo '</div>'

echo '
            </div>
        </div>
    </div>
</div>'

echo '
<p>&nbsp;</p>
<div class="row">
    <div class="col-md-6"><p><b>Dokumente in Auswahl:</b> '"${run_count}"'</p></div>
    <div class="col-md-6"><p><b>Trend-Eintraege in Auswahl:</b> '"${item_count}"'</p></div>
</div>'

# Lazy-loadable sections
echo '
<div class="accordion" id="Accordion-TrendMethod">
    <div class="accordion-item border-start-0 border-end-0" style="border-style: dashed none dashed none; size: 1px;">
        <h2 class="accordion-header" id="Heading-TrendMethod">
            <button class="accordion-button collapsed bg-white synocr-accordion-glow-off trend-accordion-btn" type="button" data-bs-toggle="collapse" data-bs-target="#Collapse-TrendMethod" data-trend-section="method" aria-expanded="false" aria-controls="Collapse-TrendMethod">
                <span class="synocr-text-blue">Kumuliert und gruppiert (Methode + Begriff)</span>
            </button>
        </h2>
        <div id="Collapse-TrendMethod" class="accordion-collapse collapse border-white" aria-labelledby="Heading-TrendMethod" data-bs-parent="#Accordion-TrendMethod">
            <div class="accordion-body">
                <div class="trend-spinner spinner-border text-primary d-none" role="status"><span class="visually-hidden">Loading...</span></div>
                <div id="trend-section-method"><p class="text-muted mb-0">Abschnitt aufklappen zum Laden.</p></div>
            </div>
        </div>
    </div>
</div>'

echo '
<div class="accordion" id="Accordion-TrendTerm">
    <div class="accordion-item border-start-0 border-end-0" style="border-style: dashed none dashed none; size: 1px;">
        <h2 class="accordion-header" id="Heading-TrendTerm">
            <button class="accordion-button collapsed bg-white synocr-accordion-glow-off trend-accordion-btn" type="button" data-bs-toggle="collapse" data-bs-target="#Collapse-TrendTerm" data-trend-section="term" aria-expanded="false" aria-controls="Collapse-TrendTerm">
                <span class="synocr-text-blue">Kumuliert nach Begriff (methodenuebergreifend)</span>
            </button>
        </h2>
        <div id="Collapse-TrendTerm" class="accordion-collapse collapse border-white" aria-labelledby="Heading-TrendTerm" data-bs-parent="#Accordion-TrendTerm">
            <div class="accordion-body">
                <div class="trend-spinner spinner-border text-primary d-none" role="status"><span class="visually-hidden">Loading...</span></div>
                <div id="trend-section-term"><p class="text-muted mb-0">Abschnitt aufklappen zum Laden.</p></div>
            </div>
        </div>
    </div>
</div>'

echo '
<div class="accordion" id="Accordion-TrendRecent">
    <div class="accordion-item border-start-0 border-end-0" style="border-style: dashed none dashed none; size: 1px;">
        <h2 class="accordion-header" id="Heading-TrendRecent">
            <button class="accordion-button collapsed bg-white synocr-accordion-glow-off trend-accordion-btn" type="button" data-bs-toggle="collapse" data-bs-target="#Collapse-TrendRecent" data-trend-section="recent" aria-expanded="false" aria-controls="Collapse-TrendRecent">
                <span class="synocr-text-blue">Letzte Dokumente in der Auswahl</span>
            </button>
        </h2>
        <div id="Collapse-TrendRecent" class="accordion-collapse collapse border-white" aria-labelledby="Heading-TrendRecent" data-bs-parent="#Accordion-TrendRecent">
            <div class="accordion-body">
                <div class="trend-spinner spinner-border text-primary d-none" role="status"><span class="visually-hidden">Loading...</span></div>
                <div id="trend-section-recent"><p class="text-muted mb-0">Abschnitt aufklappen zum Laden.</p></div>
            </div>
        </div>
    </div>
</div>'

echo '
<script>
(function () {
    var profile = "'"${trend_profile_selected}"'";
    var addTagTerm = "'"$(html_escape "${trend_add_term}")"'";
    var loading = {};
    var termPaging = { loading: false, hasMore: false, nextOffset: 0 };

    function applyTermMeta($scope) {
        var $meta = $scope.find(".trend-term-meta").first();
        if ($meta.length === 0) {
            termPaging.hasMore = false;
            termPaging.nextOffset = 0;
            return;
        }
        termPaging.nextOffset = parseInt($meta.data("nextOffset"), 10) || 0;
        termPaging.hasMore = String($meta.data("hasMore")) === "1";
    }

    function ensureTermLoadMoreIndicator() {
        var $target = $("#trend-section-term");
        if ($target.find(".trend-term-load-more").length === 0) {
            $target.append("<div class=\"trend-term-load-more text-center py-2 d-none\"><span class=\"spinner-border spinner-border-sm text-primary\" role=\"status\" aria-hidden=\"true\"></span></div>");
        }
    }

    function loadMoreTermRows() {
        var $target = $("#trend-section-term");
        if ($target.length === 0 || termPaging.loading || !termPaging.hasMore) {
            return;
        }

        termPaging.loading = true;
        ensureTermLoadMoreIndicator();
        $target.find(".trend-term-load-more").removeClass("d-none");

        var url = "index.cgi?page=trends&trend_profile=" + encodeURIComponent(profile) +
                  "&trend_partial=term&trend_offset=" + encodeURIComponent(termPaging.nextOffset) +
                  "&trend_limit=50";

        $.get(url, function (resp) {
            var $tmp = $("<div>").html(resp);
            var $newRows = $tmp.find("#trend-partial-term tbody tr");
            var $tbody = $target.find("tbody");
            if ($tbody.length > 0 && $newRows.length > 0) {
                $tbody.append($newRows);
            }
            applyTermMeta($tmp);
        }).always(function () {
            termPaging.loading = false;
            if (!termPaging.hasMore) {
                $target.find(".trend-term-load-more").addClass("d-none");
            }
        });
    }

    function maybeLoadMoreTermsOnScroll() {
        var $target = $("#trend-section-term");
        if ($target.length === 0 || !termPaging.hasMore || termPaging.loading) {
            return;
        }
        var sectionBottom = $target.offset().top + $target.outerHeight();
        var viewportBottom = $(window).scrollTop() + $(window).height();
        if (viewportBottom + 120 >= sectionBottom) {
            loadMoreTermRows();
        }
    }

    function loadSection(section, forceReload) {
        if (loading[section]) {
            return;
        }
        var $target = $("#trend-section-" + section);
        var $spinner = $target.siblings(".trend-spinner");

        if (!forceReload && $target.data("loaded") === "1") {
            return;
        }

        var url = "index.cgi?page=trends&trend_profile=" + encodeURIComponent(profile) + "&trend_partial=" + encodeURIComponent(section);
        if (section === "term") {
            url += "&trend_offset=0&trend_limit=50";
            termPaging.hasMore = false;
            termPaging.nextOffset = 0;
        }

        loading[section] = true;
        $spinner.removeClass("d-none");
        $target.html("");

        $target.load(url + " #trend-partial-" + section, function (_response, status) {
            loading[section] = false;
            $spinner.addClass("d-none");
            if (status !== "success") {
                $target.html("<p class=\"text-danger mb-0\">Laden fehlgeschlagen.</p>");
                return;
            }
            if (section === "term") {
                applyTermMeta($target);
                ensureTermLoadMoreIndicator();
                maybeLoadMoreTermsOnScroll();
            }
            $target.data("loaded", "1");
        });
    }

    $(".trend-accordion-btn").on("click", function () {
        var section = $(this).data("trend-section");
        loadSection(section, false);
    });

    $(".accordion-collapse").on("shown.bs.collapse", function () {
        var $button = $(this).siblings(".accordion-header").find(".trend-accordion-btn");
        var section = $button.data("trend-section");
        if (section) {
            loadSection(section, false);
        }
    });

    $(window).on("scroll", function () {
        maybeLoadMoreTermsOnScroll();
    });

    // Fallback: if a section is already open when page finishes rendering, load it.
    $(".trend-accordion-btn").each(function () {
        var section = $(this).data("trend-section");
        var targetSelector = $(this).attr("data-bs-target");
        if (!section || !targetSelector) {
            return;
        }
        if ($(targetSelector).hasClass("show")) {
            loadSection(section, false);
        }
    });

    if (addTagTerm) {
        // Reload term section immediately after add-tag action so button state updates.
        loadSection("term", true);
        var collapseEl = document.getElementById("Collapse-TrendTerm");
        if (collapseEl) {
            var bsCollapse = bootstrap.Collapse.getOrCreateInstance(collapseEl, { toggle: false });
            bsCollapse.show();
        }
    }

    $(document).on("click", ".trend-add-tag-btn", function () {
        var $btn = $(this);
        if ($btn.prop("disabled")) {
            return;
        }

        var profileId = $btn.data("profile");
        var term = $btn.data("term");
        if (!profileId || !term) {
            return;
        }

        $btn.prop("disabled", true).addClass("position-relative");
        $btn.data("origText", $btn.text());
        $btn.css("color", "transparent");
        if ($btn.find(".trend-inline-spinner").length === 0) {
            $btn.append("<span class=\"trend-inline-spinner spinner-border spinner-border-sm position-absolute top-50 start-50 translate-middle\" role=\"status\" aria-hidden=\"true\"></span>");
        }

        var url = "index.cgi?page=trends-add-tag&trend_profile=" + encodeURIComponent(profileId) +
                  "&trend_add_term=" + encodeURIComponent(term) + "&trend_ajax=1";

        $.get(url, function (resp) {
            var result = "";
            var text = String(resp || "");
            var match = text.match(/__SYNOCR_AJAX_RESULT__:(ok|exists|invalid_profile|invalid_term|error)__/);
            if (match && match[1]) {
                result = match[1];
            }
            $btn.find(".trend-inline-spinner").remove();
            $btn.css("color", "");

            if (result === "ok") {
                $btn.removeClass("btn-primary btn-secondary btn-danger").addClass("btn-success");
                $btn.text("Uebernommen");
                $btn.prop("disabled", true);
                return;
            }

            if (result === "exists") {
                $btn.removeClass("btn-primary btn-success btn-danger").addClass("btn-secondary");
                $btn.text("Vorhanden");
                $btn.prop("disabled", true);
                return;
            }

            $btn.removeClass("btn-primary btn-success btn-secondary").addClass("btn-danger");
            $btn.text("Fehler");
            $btn.prop("disabled", false);
        }).fail(function () {
            $btn.find(".trend-inline-spinner").remove();
            $btn.css("color", "");
            $btn.removeClass("btn-primary btn-success btn-secondary").addClass("btn-danger");
            $btn.text("Fehler");
            $btn.prop("disabled", false);
        });
    });
})();
</script>'

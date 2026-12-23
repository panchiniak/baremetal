#!/usr/bin/env bash
# Formatters for `baremetal chain-connect --status`.
# Self-contained: uses only bash plus the ruby/yaml/json stdlibs already
# required by baremetal for reading the chain registry.
#
# Formats: text (default), diagram, json, html.
#   text    – plain readable listing (unchanged legacy output)
#   diagram – topology drawing made of text (UTF-8 box drawing, ASCII fallback)
#   json    – engine-neutral topology document (feed any graph engine)
#   html    – self-contained HTML page that renders the topology in a browser
#             (Cytoscape.js + dagre loaded from a pinned CDN; a static table
#             fallback is shown when the CDN is unreachable)

# ── Dispatcher ────────────────────────────────────────────────────────────────

# Usage: baremetal_chain_format <format> <chains_yml>
baremetal_chain_format() {
  local format="$1"
  local chains_yml="$2"

  # The diagram uses UTF-8 box drawing; fall back to plain ASCII on
  # non-UTF-8 terminals (locale) or dumb terminals.
  if [ "$format" = "diagram" ]; then
    case "$(locale charmap 2>/dev/null)" in
      UTF-8|UTF8|utf-8|utf8) ;;
      *) export BAREMETAL_ASCII_ONLY=1 ;;
    esac
    [ "${TERM:-}" = "dumb" ] && export BAREMETAL_ASCII_ONLY=1
  fi

  # Missing file, unreadable file, or zero chains → format-specific empty view.
  # (The ruby probe exits 0 when the registry holds no chains.)
  if [ ! -f "$chains_yml" ] || ruby -ryaml -e 'exit(((YAML.load_file(ARGV[0]) || {})["chains"] || {}).empty? ? 0 : 1)' "$chains_yml" 2>/dev/null; then
    baremetal_chain_format_empty "$format" "$chains_yml"
    return
  fi

  case "$format" in
    text)    baremetal_chain_format_text "$chains_yml" ;;
    diagram) baremetal_chain_format_diagram "$chains_yml" ;;
    json)    baremetal_chain_format_json "$chains_yml" ;;
    html)    baremetal_chain_format_html "$chains_yml" ;;
    *)       baremetal_log "Unknown chain format: $format"; exit 1 ;;
  esac
}

# Empty-state output, one variant per format.
baremetal_chain_format_empty() {
  local format="$1"
  local chains_yml="$2"

  case "$format" in
    json)
      cat <<EOF
{
  "version": 1,
  "generated_at": "$(date -u '+%Y-%m-%dT%H:%M:%SZ')",
  "source": "$chains_yml",
  "chains": [],
  "nodes": [],
  "links": []
}
EOF
      ;;
    html)
      cat <<EOF
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>SSH chain topology — baremetal</title>
<style>body{font-family:system-ui,sans-serif;margin:2em;max-width:44em;color:#222}pre{background:#f4f4f4;border:1px solid #ddd;border-radius:6px;padding:8px 12px;display:inline-block}</style>
</head>
<body>
<h1>SSH chain topology</h1>
<p>No chains registered. Create one with:</p>
<pre>baremetal chain-connect &lt;IP1&gt; &lt;IP2&gt; [&lt;IP3&gt; ...]</pre>
<p>or register an existing chain without moving any keys:</p>
<pre>baremetal chain-connect --status-update &lt;IP1&gt; &lt;IP2&gt; [&lt;IP3&gt; ...]</pre>
</body>
</html>
EOF
      ;;
    *)
      echo ""
      echo "  No chains registered."
      echo ""
      echo "  Create one with:  baremetal chain-connect <IP1> <IP2> [<IP3> ...]"
      echo ""
      ;;
  esac
}

# ── Human-readable topology (default) ─────────────────────────────────────────

baremetal_chain_format_text() {
  local chains_yml="$1"

  # `# encoding: utf-8` must open the program: under a C/ASCII locale ruby
  # would otherwise refuse to parse the UTF-8 glyph literals below.
  ruby -ryaml -e '# encoding: utf-8' -e '
    data = YAML.load_file(ARGV[0])
    chains = data["chains"] || {}
    exit 0 if chains.empty?

    chains.each do |name, cfg|
      ips = cfg["ips"] || []
      hostnames = cfg["hostnames"] || {}
      users = cfg["users"] || Array.new(ips.length, cfg["user"] || "vagrant")
      sudo_flag = cfg["sudo"] ? "yes" : "no"
      created = cfg["created"] || "unknown"
      last_verified = cfg["last_verified"] || "never"
      hops = cfg["hops"] || {}

      # Helper: format IP with hostname if available.
      fmt = lambda { |ip| hostnames[ip] && !hostnames[ip].empty? ? "#{ip} (#{hostnames[ip]})" : ip }

      path_str = ips.map { |ip| fmt.call(ip) }.join(" → ")

      user_line = if users.uniq.length == 1
                    "User:  #{users[0]}"
                  else
                    "Users: " + ips.zip(users).map { |ip, u| "#{u}@#{ip}" }.join(", ")
                  end

      puts ""
      puts "  Chain: #{name}"
      puts "  Path:  #{path_str}"
      puts "  #{user_line}"
      puts "  Sudo:  #{sudo_flag} (last host)"
      puts "  Created:       #{created}"
      puts "  Last verified: #{last_verified}"
      puts ""

      # Consecutive hops.
      (0...ips.length - 1).each do |i|
        hop_key = "#{ips[i]}->#{ips[i+1]}"
        hop = hops[hop_key]
        if hop
          status = hop["status"] == "ok" ? "✔" : "✘"
          verified = hop["last_verified"] || "never"
          puts "    #{status} #{fmt.call(ips[i])} → #{fmt.call(ips[i+1])}  (#{hop["status"]}, verified #{verified})"
        else
          puts "    ? #{fmt.call(ips[i])} → #{fmt.call(ips[i+1])}  (not checked)"
        end
      end

      # Direct hops from first host.
      if ips.length > 2
        puts ""
        puts "  Direct from #{fmt.call(ips[0])}:"
        (2...ips.length).each do |t|
          hop_key = "#{ips[0]}->#{ips[t]}"
          hop = hops[hop_key]
          if hop
            status = hop["status"] == "ok" ? "✔" : "✘"
            verified = hop["last_verified"] || "never"
            puts "    #{status} #{fmt.call(ips[0])} → #{fmt.call(ips[t])}  (#{hop["status"]}, verified #{verified})"
          else
            puts "    ? #{fmt.call(ips[0])} → #{fmt.call(ips[t])}  (not checked)"
          end
        end
      end

      puts ""
    end
  ' "$chains_yml"
}

# ── Topology diagram made of text ─────────────────────────────────────────────

baremetal_chain_format_diagram() {
  local chains_yml="$1"

  # `# encoding: utf-8` must open the program: under a C/ASCII locale ruby
  # would otherwise refuse to parse the UTF-8 glyph literals below.
  ruby -ryaml -e '# encoding: utf-8' -e '
    data = YAML.load_file(ARGV[0])
    chains = data["chains"] || {}
    exit 0 if chains.empty?

    ascii = ENV["BAREMETAL_ASCII_ONLY"] == "1"

    if ascii
      tl, tr, bl, br = "+", "+", "+", "+"
      hz, vt = "-", "|"
      tee_dn, tee_up = "+", "+"
      arrow = "v"
      ok_g, fail_g, unk_g = "OK", "FAIL", "?"
      dir_g = "->"
      sep_g = "|"
    else
      tl, tr, bl, br = "┌", "┐", "└", "┘"
      hz, vt = "─", "│"
      tee_dn, tee_up = "┬", "┴"
      arrow = "▼"
      ok_g, fail_g, unk_g = "✔", "✘", "?"
      dir_g = "→"
      sep_g = "·"
    end

    # Hop marker: ✔ ok, ✘ failed, ? unchecked/unknown.
    marker = lambda do |hop|
      case (hop || {})["status"].to_s
      when "ok" then ok_g
      when "fail", "failed", "error", "down" then fail_g
      else unk_g
      end
    end

    # Draw a titled frame around a list of content lines.
    frame = lambda do |title, lines|
      w = [title.length, *lines.map(&:length)].max
      puts "  " + tl + hz + " " + title.ljust(w) + " " + hz + tr
      lines.each { |l| puts "  " + vt + "  " + l.ljust(w) + "  " + vt }
      puts "  " + bl + hz * (w + 4) + br
    end

    chains.each_with_index do |(name, cfg), ci|
      ips = (cfg["ips"] || []).map(&:to_s)
      hostnames = cfg["hostnames"] || {}
      hops = cfg["hops"] || {}
      users = cfg["users"] || Array.new(ips.length, cfg["user"] || "vagrant")
      user_str = users.uniq.length == 1 ? users[0].to_s : ips.zip(users).map { |ip, u| "#{u}@#{ip}" }.join(",")
      sudo_flag = cfg["sudo"] ? "yes" : "no"
      created = cfg["created"] || "unknown"
      last_verified = cfg["last_verified"] || "never"

      # Node label: hostname when known, otherwise the bare IP.
      label = lambda do |ip|
        h = hostnames[ip]
        h && !h.to_s.empty? ? h.to_s : ip.to_s
      end

      role_of = lambda do |i|
        if ips.length == 1 then "standalone"
        elsif i == 0 then "origin"
        elsif i == ips.length - 1 then "target"
        else "intermediate"
        end
      end

      # One shared box width per chain so every node lines up.
      inner = ips.each_with_index.map { |ip, i| [label.call(ip).length, ip.length, role_of.call(i).length].max }.max
      inner = [inner, 4].max
      boxw = inner + 6                       # 2 spaces of padding per side + corners
      center = boxw / 2                      # column of the vertical connector
      middle_w = boxw - 2

      box_top_plain = tl + hz * middle_w + tr
      box_top_tee   = tl + hz * (center - 1) + tee_up + hz * (middle_w - center) + tr
      box_bot_plain = bl + hz * middle_w + br
      box_bot_tee   = bl + hz * (center - 1) + tee_dn + hz * (middle_w - center) + br

      lines = []
      lines << "user: #{user_str}   sudo(last): #{sudo_flag}   created: #{created}"
      lines << "last verified: #{last_verified}"
      lines << ""

      ips.each_with_index do |ip, i|
        lines << (i > 0 ? box_top_tee : box_top_plain)
        lines << vt + "  " + label.call(ip).ljust(inner) + "  " + vt
        lines << vt + "  " + ip.ljust(inner) + "  " + vt
        lines << vt + "  " + role_of.call(i).ljust(inner) + "  " + vt
        lines << (i < ips.length - 1 ? box_bot_tee : box_bot_plain)

        next if i == ips.length - 1

        hop = hops["#{ip}->#{ips[i+1]}"]
        m = marker.call(hop)
        status = (hop || {})["status"].to_s
        status = "unchecked" if status.empty?
        hop_verified = (hop || {})["last_verified"] || "never"
        lines << " " * center + vt
        lines << " " * center + "#{m} hop #{i + 1} #{sep_g} #{status} #{sep_g} verified #{hop_verified}"
        lines << " " * center + vt
      end

      # Direct access from the first host to deeper hosts (key propagation).
      if ips.length > 2
        lines << ""
        lines << "Direct from #{label.call(ips[0])} (#{ips[0]}):"
        (2...ips.length).each do |t|
          hop = hops["#{ips[0]}->#{ips[t]}"]
          m = marker.call(hop)
          status = (hop || {})["status"].to_s
          status = "unchecked" if status.empty?
          hop_verified = (hop || {})["last_verified"] || "never"
          lines << "  #{m} #{label.call(ips[0])} #{dir_g} #{label.call(ips[t])} (#{ips[t]})  #{sep_g}  #{status} #{sep_g} verified #{hop_verified}"
        end
      end

      puts "" if ci > 0
      frame.call("Chain: #{name}", lines)
    end

    # ── Machines overview: every machine once, with its roles and chains. ──
    nodes = {}
    chains.each do |name, cfg|
      ips = (cfg["ips"] || []).map(&:to_s)
      hostnames = cfg["hostnames"] || {}
      ips.each_with_index do |ip, i|
        h = hostnames[ip]
        h = nil if h.to_s.empty?
        role = if ips.length == 1 then "standalone"
               elsif i == 0 then "origin"
               elsif i == ips.length - 1 then "target"
               else "intermediate"
               end
        n = nodes[ip] ||= { "host" => h || ip, "roles" => [], "chains" => [] }
        n["roles"] << role unless n["roles"].include?(role)
        n["chains"] << name unless n["chains"].include?(name)
      end
    end

    lines = []
    nodes.keys.sort.each do |ip|
      n = nodes[ip]
      lines << "  #{ip.ljust(18)} #{n["host"].to_s.ljust(20)} #{n["roles"].join("/").ljust(24)} chains: #{n["chains"].join(", ")}"
    end
    lines << ""
    lines << "Legend:  #{ok_g} ok   #{fail_g} failed   #{unk_g} unchecked   #{dir_g} SSH access direction"
    lines << "Roles:   origin #{dir_g} intermediate #{dir_g} target"
    puts ""
    frame.call("Machines", lines)
  ' "$chains_yml"
}

# ── Engine-neutral topology JSON ──────────────────────────────────────────────

baremetal_chain_format_json() {
  local chains_yml="$1"

  ruby -ryaml -rjson -rtime -e '
    data = YAML.load_file(ARGV[0])
    chains = data["chains"] || {}

    nodes_by_ip = {}
    chains_json = []
    links = []

    chains.each do |name, cfg|
      ips = (cfg["ips"] || []).map(&:to_s)
      hostnames = cfg["hostnames"] || {}
      hops = cfg["hops"] || {}
      users = cfg["users"] || Array.new(ips.length, cfg["user"] || "vagrant")

      ips.each_with_index do |ip, index|
        hostname = hostnames[ip]
        hostname = nil if hostname.to_s.empty?
        roles = []
        roles << "origin" if index == 0
        roles << "target" if index == ips.length - 1 && ips.length > 1
        roles << "intermediate" if index > 0 && index < ips.length - 1
        roles << "standalone" if ips.length == 1

        node = nodes_by_ip[ip] ||= {
          "id" => ip,
          "ip" => ip,
          "hostname" => hostname,
          "label" => hostname || ip,
          "roles" => [],
          "chains" => [],
          "user" => users[index],
          "sudo" => !!cfg["sudo"],
          "created" => cfg["created"],
          "last_verified" => cfg["last_verified"]
        }
        roles.each { |role| node["roles"] << role unless node["roles"].include?(role) }
        node["chains"] << name.to_s unless node["chains"].include?(name.to_s)
      end

      chains_json << {
        "id" => name.to_s,
        "ips" => ips,
        "users" => users,
        "user" => users[0],
        "sudo" => !!cfg["sudo"],
        "created" => cfg["created"],
        "last_verified" => cfg["last_verified"]
      }

      (0...ips.length - 1).each do |i|
        key = "#{ips[i]}->#{ips[i+1]}"
        hop = hops[key] || {}
        links << {
          "id" => key,
          "source" => ips[i],
          "target" => ips[i+1],
          "kind" => "consecutive",
          "hop_index" => i + 1,
          "status" => hop["status"] || "unchecked",
          "verified" => hop["last_verified"],
          "chains" => [name.to_s]
        }
      end

      if ips.length > 2
        (2...ips.length).each do |t|
          key = "#{ips[0]}->#{ips[t]}"
          hop = hops[key] || {}
          links << {
            "id" => key,
            "source" => ips[0],
            "target" => ips[t],
            "kind" => "direct",
            "hop_index" => t,
            "status" => hop["status"] || "unchecked",
            "verified" => hop["last_verified"],
            "chains" => [name.to_s]
          }
        end
      end
    end

    # Merge links that appear in more than one saved chain.
    merged = {}
    links.each do |link|
      if merged[link["id"]]
        existing = merged[link["id"]]
        existing["chains"] |= link["chains"]
        # Prefer the freshest verification and its matching status.
        a = existing["verified"].to_s
        b = link["verified"].to_s
        if b > a
          existing["verified"] = link["verified"]
          existing["status"] = link["status"]
        end
      else
        merged[link["id"]] = link
      end
    end

    result = {
      "version" => 1,
      "generated_at" => Time.now.utc.iso8601,
      "source" => ARGV[0],
      "chains" => chains_json,
      "nodes" => nodes_by_ip.values.sort_by { |n| n["id"] },
      "links" => merged.values.sort_by { |l| l["id"] }
    }

    puts JSON.pretty_generate(result)
  ' "$chains_yml"
}

# ── Self-contained browser viewer (Cytoscape.js + dagre) ──────────────────────

baremetal_chain_format_html() {
  local chains_yml="$1"
  local viewer_tpl
  viewer_tpl="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/baremetal-chain-viewer.html"

  if [ ! -r "$viewer_tpl" ]; then
    baremetal_log "Viewer template not found: $viewer_tpl"
    return 1
  fi

  local data_json
  data_json="$(baremetal_chain_format_json "$chains_yml")" || return 1

  # Embed the JSON inside the <script> block of the template.  Escape the
  # characters that could terminate the block or confuse the HTML parser
  # (the \uXXXX forms decode back to the original bytes when parsed).
  printf '%s' "$data_json" | ruby -e '
    tpl = File.read(ARGV[0])
    json = STDIN.read
    json = json.gsub("&", "\\u0026").gsub("<", "\\u003c").gsub(">", "\\u003e")
    print tpl.sub("__BAREMETAL_TOPOLOGY_JSON__", json)
  ' "$viewer_tpl"
}

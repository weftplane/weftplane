{{/*
Common labels for the secret-bootstrap hook resources.
*/}}
{{- define "weftplane.secretBootstrap.labels" -}}
app.kubernetes.io/name: weftplane
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/component: secret-bootstrap
{{- end }}

{{/*
Pod and container security contexts shared by the bootstrap hook Jobs.
*/}}
{{- define "weftplane.bootstrap.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: 65534
runAsGroup: 65534
fsGroup: 65534
seccompProfile:
  type: RuntimeDefault
{{- end }}

{{- define "weftplane.bootstrap.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: ["ALL"]
{{- end }}

{{/*
Resolve an opt-in boolean value. Missing/null is false; any non-boolean
(including the string "true") fails the render. Call with
(dict "value" <value> "key" "<key name>"). Returns the string "true" or
"false" so callers can compare with eq.
*/}}
{{- define "weftplane.optBool" -}}
{{- $v := .value -}}
{{- if kindIs "invalid" $v -}}
{{- "false" -}}
{{- else if not (kindIs "bool" $v) -}}
{{- fail (printf "weftplane umbrella: %s must be a boolean (true/false), got %s" .key (kindOf $v)) -}}
{{- else if $v -}}
{{- "true" -}}
{{- else -}}
{{- "false" -}}
{{- end -}}
{{- end }}

{{/*
Resolve a networkPolicy.enabled switch. Absent defaults to true; a present
non-boolean fails the render. Helm strips explicit nulls before templates, so
`enabled: null` is rejected by the component chart guard, not here. Call with
(dict "np" <networkPolicy map> "key" "<key name>"). Returns the string
"true" or "false" so callers can compare with eq.
*/}}
{{- define "weftplane.npEnabled" -}}
{{- $np := .np -}}
{{- if kindIs "invalid" $np -}}
{{- $np = dict -}}
{{- end -}}
{{- if not (kindIs "map" $np) -}}
{{- fail (printf "weftplane umbrella: %s must be a map, got %s" .key (kindOf $np)) -}}
{{- end -}}
{{- $v := true -}}
{{- if hasKey $np "enabled" -}}
{{- $v = index $np "enabled" -}}
{{- end -}}
{{- if not (kindIs "bool" $v) -}}
{{- fail (printf "weftplane umbrella: %s must be a boolean (true/false), got %s" .key (kindOf $v)) -}}
{{- end -}}
{{- if $v -}}
{{- "true" -}}
{{- else -}}
{{- "false" -}}
{{- end -}}
{{- end }}

{{/*
Validate a CIDR list and return it as a JSON list. Call with
(dict "raw" <value> "key" "<key name>" "rejectCatchAll" <bool>
"catchAllHint" "<text>"). Accepts a list or Helm --set string form
([] / {} / [10.0.0.0/8, fd00::/64] / CSV). Empty/nil list entries are
skipped. Each entry must be <ip>/<prefix> with no whitespace or zone:
IPv4 is exactly four decimal octets 0..255 with prefix 0..32; IPv6 is
hex groups of 1..4 digits (at most one "::"; without it exactly 8 groups,
with it fewer than 8) with prefix 0..128. Malformed entries fail the
render. Catch-all means prefix length 0 for either family (any
<addr>/0); with rejectCatchAll it fails and catchAllHint should name the
component's allowAny flag.
*/}}
{{- define "weftplane.cidrList" -}}
{{- $out := list -}}
{{- $raw := .raw -}}
{{- $key := .key -}}
{{- $items := list -}}
{{- if kindIs "invalid" $raw -}}
{{- fail (printf "weftplane umbrella: %s must be a list of IPv4/IPv6 CIDRs" $key) -}}
{{- else if kindIs "slice" $raw -}}
{{- $items = $raw -}}
{{- else if kindIs "map" $raw -}}
{{- if gt (len $raw) 0 -}}
{{- fail (printf "weftplane umbrella: %s must be a list of IPv4/IPv6 CIDRs; got a non-empty map" $key) -}}
{{- end -}}
{{- else if kindIs "string" $raw -}}
{{- $s := trim $raw -}}
{{- if eq $s "" -}}
{{- fail (printf "weftplane umbrella: %s must be a list of IPv4/IPv6 CIDRs; empty string is not a valid list" $key) -}}
{{- end -}}
{{- if and (hasPrefix "[" $s) (hasSuffix "]" $s) -}}
{{- $s = trim (trimSuffix "]" (trimPrefix "[" $s)) -}}
{{- else if and (hasPrefix "{" $s) (hasSuffix "}" $s) -}}
{{- $s = trim (trimSuffix "}" (trimPrefix "{" $s)) -}}
{{- end -}}
{{- range (splitList "," $s) -}}
{{- $p := trim . -}}
{{- if $p -}}
{{- $items = append $items $p -}}
{{- end -}}
{{- end -}}
{{- else -}}
{{- fail (printf "weftplane umbrella: %s must be a list of IPv4/IPv6 CIDRs, got %s" $key (kindOf $raw)) -}}
{{- end -}}
{{- range $item := $items -}}
{{- if not (kindIs "invalid" $item) -}}
{{- $s := trim (toString $item) -}}
{{- if ne $s "" -}}
{{- if regexMatch "[[:space:]]" $s -}}
{{- fail (printf "weftplane umbrella: %s entry %q must not contain whitespace" $key $s) -}}
{{- end -}}
{{- $parts := splitList "/" $s -}}
{{- if ne (len $parts) 2 -}}
{{- fail (printf "weftplane umbrella: %s entry %q must be an IPv4/IPv6 CIDR (address/prefix)" $key $s) -}}
{{- end -}}
{{- $addr := index $parts 0 -}}
{{- $prefix := index $parts 1 -}}
{{- if not (regexMatch "^(0|[1-9][0-9]{0,2})$" $prefix) -}}
{{- fail (printf "weftplane umbrella: %s entry %q has an invalid prefix length (expected decimal 0..32 for IPv4 or 0..128 for IPv6)" $key $s) -}}
{{- end -}}
{{- $bits := atoi $prefix -}}
{{- if contains ":" $addr -}}
{{- if regexMatch "[^0-9A-Fa-f:]" $addr -}}
{{- fail (printf "weftplane umbrella: %s entry %q is not a valid IPv6 CIDR" $key $s) -}}
{{- end -}}
{{- $parts6 := splitList "::" $addr -}}
{{- if gt (len $parts6) 2 -}}
{{- fail (printf "weftplane umbrella: %s entry %q is not a valid IPv6 CIDR (at most one '::' is allowed)" $key $s) -}}
{{- end -}}
{{- if eq (len $parts6) 2 -}}
{{- $left := index $parts6 0 -}}
{{- $right := index $parts6 1 -}}
{{- $count := 0 -}}
{{- if $left -}}
{{- range (splitList ":" $left) -}}
{{- if not (regexMatch "^[0-9A-Fa-f]{1,4}$" .) -}}
{{- fail (printf "weftplane umbrella: %s entry %q is not a valid IPv6 CIDR (bad group %q)" $key $s .) -}}
{{- end -}}
{{- $count = add $count 1 -}}
{{- end -}}
{{- end -}}
{{- if $right -}}
{{- range (splitList ":" $right) -}}
{{- if not (regexMatch "^[0-9A-Fa-f]{1,4}$" .) -}}
{{- fail (printf "weftplane umbrella: %s entry %q is not a valid IPv6 CIDR (bad group %q)" $key $s .) -}}
{{- end -}}
{{- $count = add $count 1 -}}
{{- end -}}
{{- end -}}
{{- if ge $count 8 -}}
{{- fail (printf "weftplane umbrella: %s entry %q is not a valid IPv6 CIDR ('::' must stand in for at least one group, so fewer than 8 groups may be written explicitly)" $key $s) -}}
{{- end -}}
{{- else -}}
{{- $groups := splitList ":" $addr -}}
{{- if ne (len $groups) 8 -}}
{{- fail (printf "weftplane umbrella: %s entry %q is not a valid IPv6 CIDR (expected 8 groups or a single '::')" $key $s) -}}
{{- end -}}
{{- range $groups -}}
{{- if not (regexMatch "^[0-9A-Fa-f]{1,4}$" .) -}}
{{- fail (printf "weftplane umbrella: %s entry %q is not a valid IPv6 CIDR (bad group %q)" $key $s .) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if gt $bits 128 -}}
{{- fail (printf "weftplane umbrella: %s entry %q has an IPv6 prefix out of range (0..128)" $key $s) -}}
{{- end -}}
{{- else -}}
{{- $octets := splitList "." $addr -}}
{{- if ne (len $octets) 4 -}}
{{- fail (printf "weftplane umbrella: %s entry %q is not a valid IPv4 CIDR" $key $s) -}}
{{- end -}}
{{- range $octet := $octets -}}
{{- if not (regexMatch "^(0|[1-9][0-9]{0,2})$" $octet) -}}
{{- fail (printf "weftplane umbrella: %s entry %q is not a valid IPv4 CIDR" $key $s) -}}
{{- end -}}
{{- if gt (atoi $octet) 255 -}}
{{- fail (printf "weftplane umbrella: %s entry %q has an IPv4 octet out of range (0..255)" $key $s) -}}
{{- end -}}
{{- end -}}
{{- if gt $bits 32 -}}
{{- fail (printf "weftplane umbrella: %s entry %q has an IPv4 prefix out of range (0..32)" $key $s) -}}
{{- end -}}
{{- end -}}
{{- if and $.rejectCatchAll (eq $bits 0) -}}
{{- fail (printf "weftplane umbrella: %s entry %q is a catch-all CIDR (prefix length 0); pin narrower CIDRs%s" $key $s (default "" $.catchAllHint)) -}}
{{- end -}}
{{- $out = append $out $s -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end }}

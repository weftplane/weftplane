{{/*
Common labels for the secret-bootstrap hook resources.
*/}}
{{- define "weftplane.secretBootstrap.labels" -}}
app.kubernetes.io/name: weftplane
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/component: secret-bootstrap
{{- end }}

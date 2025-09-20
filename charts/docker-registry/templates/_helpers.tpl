{{- define "docker-registry.name" -}}
{{ include "docker-registry.fullname" . }}
{{- end -}}

{{- define "docker-registry.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{ .Values.fullnameOverride }}
{{- else -}}
{{- printf "%s-%s" .Chart.Name .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "docker-registry.labels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: Helm
{{- end -}}


{{- define "docker-registry.authSecretName" -}}
{{- if .Values.auth.existingSecret -}}
{{ .Values.auth.existingSecret }}
{{- else if .Values.auth.secretName -}}
{{ .Values.auth.secretName }}
{{- else -}}
{{ include "docker-registry.fullname" . }}-auth
{{- end -}}
{{- end -}}


{{- /*
Generate or reuse an admin password.
- If the auth Secret already exists, reuse its `password` key.
- Otherwise generate a new random string and use it consistently for all templates rendered in this release.
*/ -}}
{{- define "docker-registry.generatedPassword" -}}
{{- $secretName := include "docker-registry.authSecretName" . -}}
{{- $existing := (lookup "v1" "Secret" .Release.Namespace $secretName) -}}
{{- if $existing -}}
{{ index $existing.data "password" | b64dec }}
{{- else -}}
{{- $len := int (default 24 .Values.auth.passwordLength) -}}
{{- randAlphaNum $len -}}
{{- end -}}
{{- end -}}


{{- define "docker-registry.adminUser" -}}
{{- default "admin" .Values.auth.adminUser -}}
{{- end -}}

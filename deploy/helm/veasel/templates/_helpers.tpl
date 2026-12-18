{{/*
Expand the name of the chart.
*/}}
{{- define "veasel.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Create a default fully qualified app name.
*/}}
{{- define "veasel.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Common labels
*/}}
{{- define "veasel.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
app.kubernetes.io/name: {{ include "veasel.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/*
Selector labels for server
*/}}
{{- define "veasel.server.selectorLabels" -}}
app.kubernetes.io/name: {{ include "veasel.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: server
{{- end -}}

{{/*
Selector labels for runner
*/}}
{{- define "veasel.runner.selectorLabels" -}}
app.kubernetes.io/name: {{ include "veasel.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: runner
{{- end -}}

{{/*
Secret name for server credentials
*/}}
{{- define "veasel.secretName" -}}
{{- if .Values.secrets.existingSecret -}}
{{- .Values.secrets.existingSecret -}}
{{- else -}}
{{- printf "%s-secrets" (include "veasel.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
PVC name for server data
*/}}
{{- define "veasel.pvcName" -}}
{{- if .Values.server.persistence.existingClaim -}}
{{- .Values.server.persistence.existingClaim -}}
{{- else -}}
{{- printf "%s-data" (include "veasel.fullname" .) -}}
{{- end -}}
{{- end -}}

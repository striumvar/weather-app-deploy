{{/* Labels for every resource. Selector labels (app) stay each chart's own. */}}
{{- define "amonsul.labels" -}}
{{ include "amonsul.podLabels" . }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
{{- end }}

{{/* Labels for pod templates: no chart version, so a chart bump alone never restarts pods. */}}
{{- define "amonsul.podLabels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/part-of: amonsul
{{- end }}

{{/* Argo CD never prunes or deletes the object: not when it leaves an Application, not when the Application is deleted. */}}
{{- define "amonsul.keep" -}}
argocd.argoproj.io/sync-options: Prune=false,Delete=false
{{- end }}

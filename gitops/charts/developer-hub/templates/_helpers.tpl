{{- define "developer-hub.host" -}}
{{ .Values.hostPrefix }}{{ .Values.global.permanent.domain }}
{{- end }}
{{- define "developer-hub.gitlabHost" -}}
gitlab.{{ .Values.global.permanent.domain }}
{{- end }}
{{- define "developer-hub.placement" -}}
nodeSelector:
  {{- toYaml .Values.nodeSelector | nindent 2 }}
{{- end }}

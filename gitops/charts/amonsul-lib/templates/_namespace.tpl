{{/* A Namespace Argo CD never prunes or deletes. Args: root, name, labels (optional dict). */}}
{{- define "amonsul.namespace" -}}
apiVersion: v1
kind: Namespace
metadata:
  name: {{ .name }}
  annotations:
    argocd.argoproj.io/sync-options: Delete=false,Prune=false
  labels:
    {{- include "amonsul.labels" .root | nindent 4 }}
    {{- with .labels }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
{{- end }}

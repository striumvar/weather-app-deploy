{{/*
Jenkins controller access to one namespace: a ServiceAccount, its long-lived token Secret, and a Role
to run build pods there (pods, logs, exec, events). Args: root, namespace, name.
*/}}
{{- define "amonsul.jenkinsCloudAccess" -}}
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ .name }}
  namespace: {{ .namespace }}
  annotations:
    {{- include "amonsul.keep" . | nindent 4 }}
  labels:
    {{- include "amonsul.labels" .root | nindent 4 }}
---
apiVersion: v1
kind: Secret
metadata:
  name: {{ .name }}-token
  namespace: {{ .namespace }}
  annotations:
    {{- include "amonsul.keep" . | nindent 4 }}
    kubernetes.io/service-account.name: {{ .name }}
  labels:
    {{- include "amonsul.labels" .root | nindent 4 }}
type: kubernetes.io/service-account-token
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: {{ .name }}
  namespace: {{ .namespace }}
  annotations:
    {{- include "amonsul.keep" . | nindent 4 }}
  labels:
    {{- include "amonsul.labels" .root | nindent 4 }}
rules:
  - apiGroups: [""]
    resources: ["pods", "pods/log"]
    verbs: ["create", "delete", "get", "list", "patch", "update", "watch"]
  - apiGroups: [""]
    resources: ["pods/exec"]
    verbs: ["create", "get"]
  - apiGroups: [""]
    resources: ["events"]
    verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: {{ .name }}
  namespace: {{ .namespace }}
  annotations:
    {{- include "amonsul.keep" . | nindent 4 }}
  labels:
    {{- include "amonsul.labels" .root | nindent 4 }}
subjects:
  - kind: ServiceAccount
    name: {{ .name }}
    namespace: {{ .namespace }}
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: {{ .name }}
{{- end }}

{{/* A ServiceAccount whose pods get an AWS role (IRSA). Args: root, namespace, name, roleArn. */}}
{{- define "amonsul.irsaServiceAccount" -}}
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ .name }}
  namespace: {{ .namespace }}
  annotations:
    {{- include "amonsul.keep" . | nindent 4 }}
    eks.amazonaws.com/role-arn: {{ .roleArn | quote }}
  labels:
    {{- include "amonsul.labels" .root | nindent 4 }}
{{- end }}

{{/* A Role with the given rules, bound to one ServiceAccount. Args: root, namespace, name, serviceAccount (namespace, name), rules. */}}
{{- define "amonsul.readOnlyGrant" -}}
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: {{ .name }}
  namespace: {{ .namespace }}
  annotations:
    {{- include "amonsul.keep" . | nindent 4 }}
  labels:
    {{- include "amonsul.labels" .root | nindent 4 }}
rules:
  {{- toYaml .rules | nindent 2 }}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: {{ .name }}
  namespace: {{ .namespace }}
  annotations:
    {{- include "amonsul.keep" . | nindent 4 }}
  labels:
    {{- include "amonsul.labels" .root | nindent 4 }}
subjects:
  - kind: ServiceAccount
    name: {{ .serviceAccount.name }}
    namespace: {{ .serviceAccount.namespace }}
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: {{ .name }}
{{- end }}

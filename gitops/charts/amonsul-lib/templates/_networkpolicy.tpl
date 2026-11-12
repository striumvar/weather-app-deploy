{{/* Egress to cluster DNS. Argument: a CIDR containing the DNS Service address. */}}
{{- define "amonsul.netpol.egressDns" -}}
- to:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: kube-system
      podSelector:
        matchLabels:
          k8s-app: kube-dns
    - ipBlock:
        cidr: {{ . | quote }}
  ports:
    - protocol: UDP
      port: 53
    - protocol: TCP
      port: 53
{{- end }}

{{/* Egress on 443 to anywhere except the given CIDRs and instance metadata. Argument: list of CIDRs. */}}
{{- define "amonsul.netpol.egressHttpsExternal" -}}
- to:
    - ipBlock:
        cidr: 0.0.0.0/0
        except:
          {{- range . }}
          - {{ . | quote }}
          {{- end }}
          - "169.254.169.254/32"
  ports:
    - protocol: TCP
      port: 443
{{- end }}

{{/* Istio ambient: HBONE (15008) from the given peers, and kubelet probes from ztunnel's link-local address. Argument: list of peers. */}}
{{- define "amonsul.netpol.ingressAmbient" -}}
- from:
    {{- toYaml . | nindent 4 }}
  ports:
    - protocol: TCP
      port: 15008
- from:
    - ipBlock:
        cidr: 169.254.7.127/32
{{- end }}

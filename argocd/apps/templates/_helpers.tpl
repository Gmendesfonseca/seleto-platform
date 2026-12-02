{{/*
One child Application. Expects: root (the chart context), name, chart, wave, and optionally values.
The wave orders Applications inside the root sync: databases and Floci, then the fake PSP, then the services.
Each service chart runs its migration as a pre-sync hook, so a migration always lands before its service.
*/}}
{{- define "seleto.app" -}}
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: {{ .name }}
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: {{ .wave | quote }}
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: {{ .root.Values.repoURL }}
    targetRevision: {{ .root.Values.revision }}
    path: charts/{{ .chart }}
    helm:
      releaseName: {{ .name }}
      {{- with .values }}
      valuesObject:
        {{- toYaml . | nindent 8 }}
      {{- end }}
  destination:
    server: https://kubernetes.default.svc
    namespace: {{ .root.Values.namespace }}
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
    retry:
      limit: 5
      backoff:
        duration: 10s
        factor: 2
        maxDuration: 3m
{{- end -}}

{{/*
One observability Application: an upstream chart from its Helm repository, with its values file read from this
repository (the "values" ref source). Expects: root (the chart context), component (a key of observability.charts) and wave.
The backends sync before the collector and Grafana, which need them to be reachable.
*/}}
{{- define "seleto.obsapp" -}}
{{- $chart := index .root.Values.observability.charts .component -}}
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: obs-{{ .component }}
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: {{ .wave | quote }}
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  sources:
    - repoURL: {{ $chart.repo }}
      chart: {{ $chart.chart }}
      targetRevision: {{ $chart.version | quote }}
      helm:
        releaseName: {{ .component }}
        valueFiles:
          - $values/observability/{{ .component }}/values.yaml
    - repoURL: {{ .root.Values.repoURL }}
      targetRevision: {{ .root.Values.revision }}
      ref: values
  destination:
    server: https://kubernetes.default.svc
    namespace: {{ .root.Values.observability.namespace }}
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
    retry:
      limit: 5
      backoff:
        duration: 10s
        factor: 2
        maxDuration: 3m
{{- end -}}

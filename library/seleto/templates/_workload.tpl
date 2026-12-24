{{/* Expects a name. */}}
{{- define "seleto.labels" -}}
app.kubernetes.io/name: {{ . }}
app.kubernetes.io/part-of: seleto
{{- end -}}

{{/* A map of variable name to value, as a container env list. */}}
{{- define "seleto.env" -}}
{{- range $name, $value := . }}
- name: {{ $name }}
  value: {{ $value | quote }}
{{- end }}
{{- end -}}

{{/* Expects the chart context, with values image, replicas, port, probePath, livenessInitialDelaySeconds, env, resources. */}}
{{- define "seleto.deployment" -}}
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ .Release.Name }}
  labels:
    {{- include "seleto.labels" .Release.Name | nindent 4 }}
spec:
  replicas: {{ .Values.replicas }}
  selector:
    matchLabels:
      app.kubernetes.io/name: {{ .Release.Name }}
  template:
    metadata:
      labels:
        {{- include "seleto.labels" .Release.Name | nindent 8 }}
    spec:
      enableServiceLinks: false
      containers:
        - name: {{ .Chart.Name }}
          image: "{{ .Values.image.repository }}:{{ .Values.image.tag }}"
          imagePullPolicy: IfNotPresent
          ports:
            - name: http
              containerPort: {{ .Values.port }}
          env:
            {{- include "seleto.env" .Values.env | trim | nindent 12 }}
          readinessProbe:
            httpGet:
              path: {{ .Values.probePath }}
              port: http
            periodSeconds: 5
            timeoutSeconds: 3
            failureThreshold: 6
          livenessProbe:
            httpGet:
              path: {{ .Values.probePath }}
              port: http
            initialDelaySeconds: {{ .Values.livenessInitialDelaySeconds }}
            periodSeconds: 10
            timeoutSeconds: 3
            failureThreshold: 6
          resources:
            {{- toYaml .Values.resources | nindent 12 }}
{{- end -}}

{{/* Expects the chart context, with the value port. */}}
{{- define "seleto.service" -}}
apiVersion: v1
kind: Service
metadata:
  name: {{ .Release.Name }}
  labels:
    {{- include "seleto.labels" .Release.Name | nindent 4 }}
spec:
  selector:
    app.kubernetes.io/name: {{ .Release.Name }}
  ports:
    - name: http
      port: {{ .Values.port }}
      targetPort: http
{{- end -}}

{{/*
A Helm hook Job that runs a command in the service image, named <release>-<name>.
Expects: ctx (the chart context), name, hook (the helm.sh/hook phases), backoffLimit, command, env (a map) and resources.
*/}}
{{- define "seleto.hookJob" -}}
{{- $fullName := printf "%s-%s" .ctx.Release.Name .name -}}
apiVersion: batch/v1
kind: Job
metadata:
  name: {{ $fullName }}
  labels:
    {{- include "seleto.labels" $fullName | nindent 4 }}
  annotations:
    helm.sh/hook: {{ .hook }}
    helm.sh/hook-delete-policy: before-hook-creation
spec:
  backoffLimit: {{ .backoffLimit }}
  template:
    metadata:
      labels:
        {{- include "seleto.labels" $fullName | nindent 8 }}
    spec:
      enableServiceLinks: false
      restartPolicy: OnFailure
      containers:
        - name: {{ .name }}
          image: "{{ .ctx.Values.image.repository }}:{{ .ctx.Values.image.tag }}"
          imagePullPolicy: IfNotPresent
          command: {{ toJson .command }}
          env:
            {{- include "seleto.env" .env | trim | nindent 12 }}
          resources:
            {{- toYaml .resources | nindent 12 }}
{{- end -}}

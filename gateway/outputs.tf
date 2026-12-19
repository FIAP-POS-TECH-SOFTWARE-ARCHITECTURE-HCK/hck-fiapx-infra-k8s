output "urls" {
  description = "URL pública de cada ambiente"
  value       = { for env, api in aws_apigatewayv2_api.api : env => api.api_endpoint }
}

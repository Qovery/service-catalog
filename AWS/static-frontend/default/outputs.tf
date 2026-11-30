output "preview_url" {
  description = "Public HTTPS preview endpoint."
  value       = aws_apigatewayv2_api.preview.api_endpoint
}

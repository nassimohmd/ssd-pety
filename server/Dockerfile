# SSD Pety sync server (PocketBase + catalog API). Pure Go, no CGO.
FROM golang:1.27-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/ssdcatalog-server .

FROM alpine:3.22
RUN apk add --no-cache ca-certificates tzdata
COPY --from=build /out/ssdcatalog-server /usr/local/bin/ssdcatalog-server
VOLUME /pb_data
EXPOSE 8090 8091
CMD ["ssdcatalog-server", "serve", "--http=0.0.0.0:8090", "--dir=/pb_data"]

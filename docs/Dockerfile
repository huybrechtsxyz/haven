FROM python:3.15-slim AS build

WORKDIR /docs

# The build context is docs/ only, so VERSIONS.env is not there: pass it in,
#   docker build --build-arg HAVEN_VERSION=$(grep ^HAVEN_VERSION= VERSIONS.env | cut -d= -f2) docs
ARG HAVEN_VERSION=dev
ENV HAVEN_VERSION=${HAVEN_VERSION}

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY . .
RUN sphinx-build -b html . _build/html

FROM nginx:alpine

COPY --from=build /docs/_build/html /usr/share/nginx/html

EXPOSE 80

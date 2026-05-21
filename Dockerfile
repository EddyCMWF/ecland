# Dockerfile for ecLand - ECMWF Land Surface Model
# Multi-stage build: build dependencies and ecLand, then create a lean runtime image.
#
# Usage:
#   Build:
#     docker build -t ecland .
#
#   Run (mount your input data and collect output):
#     docker run --rm \
#       -v /path/to/input:/data/input:ro \
#       -v /path/to/output:/data/output \
#       ecland \
#       -g <GROUP> -t <FORCING_TYPE> \
#       -i /data/input -o /data/output -w /data/work
#
#   Expected input directory layout:
#     /data/input/
#       clim/<GROUP>/surfclim_<SITE>.nc, surfinit_<SITE>.nc, ...
#       forcing/<GROUP>/met_<TYPE>HT_<SITE>.nc
#
#   Custom namelists can be mounted and passed via -n / -c flags:
#     docker run --rm \
#       -v /path/to/input:/data/input:ro \
#       -v /path/to/output:/data/output \
#       -v /path/to/my_namelist:/data/namelist:ro \
#       ecland \
#       -g GROUP -t TYPE -i /data/input -o /data/output -w /data/work \
#       -n /data/namelist
#
#   Run with MPI parallelism:
#     docker run --rm \
#       -v /path/to/input:/data/input:ro \
#       -v /path/to/output:/data/output \
#       -e NPROC=4 -e NTHREADS=2 \
#       ecland \
#       -g GROUP -t 2D -i /data/input -o /data/output -w /data/work

# ============================================================
# Stage 1: Build
# ============================================================
FROM ubuntu:24.04 AS builder

ENV DEBIAN_FRONTEND=noninteractive

# Install build dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential \
        gfortran \
        g++ \
        cmake \
        ninja-build \
        git \
        ca-certificates \
        libopenmpi-dev \
        openmpi-bin \
        libnetcdf-dev \
        libnetcdff-dev \
        python3 \
        python3-pip \
        curl \
    && rm -rf /var/lib/apt/lists/*

# Allow pip installs outside a venv (needed for fypp in field_api build)
ENV PIP_BREAK_SYSTEM_PACKAGES=1

# All dependencies and ecland install to /opt/ecland for a single portable tree
ENV INSTALL_PREFIX=/opt/ecland
ENV CMAKE_PREFIX_PATH=/opt/ecland

WORKDIR /build

# --- 1. ecbuild (CMake macros framework) ---
RUN git clone --depth 1 -b develop https://github.com/ecmwf/ecbuild /build/ecbuild-src \
    && cmake -S /build/ecbuild-src -B /build/ecbuild-build -G Ninja \
        -DCMAKE_INSTALL_PREFIX=${INSTALL_PREFIX} \
    && cmake --build /build/ecbuild-build \
    && cmake --install /build/ecbuild-build

# --- 2. eccodes (GRIB/BUFR library with Fortran bindings) ---
RUN git clone --depth 1 -b 2.44.0 https://github.com/ecmwf/eccodes /build/eccodes-src \
    && cmake -S /build/eccodes-src -B /build/eccodes-build -G Ninja \
        -DCMAKE_INSTALL_PREFIX=${INSTALL_PREFIX} \
        -DCMAKE_BUILD_TYPE=Release \
        -DENABLE_MEMFS=ON \
        -DENABLE_JPG=OFF \
        -DENABLE_PNG=OFF \
        -DENABLE_NETCDF=OFF \
        -DENABLE_JPG_LIBJASPER=OFF \
        -DENABLE_JPG_LIBOPENJPEG=OFF \
        -DENABLE_PRODUCT_GRIB=OFF \
    && cmake --build /build/eccodes-build \
    && cmake --install /build/eccodes-build

# --- 3. fiat (Fortran IFS and Arpege Toolkit) ---
RUN git clone --depth 1 -b 1.6.2 https://github.com/ecmwf-ifs/fiat /build/fiat-src \
    && cmake -S /build/fiat-src -B /build/fiat-build -G Ninja \
        -DCMAKE_INSTALL_PREFIX=${INSTALL_PREFIX} \
        -DCMAKE_BUILD_TYPE=Release \
        -DENABLE_DR_HOOK_NVTX=OFF \
    && cmake --build /build/fiat-build \
    && cmake --install /build/fiat-build

# --- 4. field_api ---
RUN git clone --depth 1 -b v0.3.9 https://github.com/ecmwf-ifs/field_api /build/field_api-src \
    && cmake -S /build/field_api-src -B /build/field_api-build -G Ninja \
        -DCMAKE_INSTALL_PREFIX=${INSTALL_PREFIX} \
        -DCMAKE_BUILD_TYPE=Release \
    && cmake --build /build/field_api-build \
    && cmake --install /build/field_api-build

# --- 5. ecland ---
COPY . /build/ecland-src
RUN cmake -S /build/ecland-src -B /build/ecland-build -G Ninja \
        -DCMAKE_INSTALL_PREFIX=${INSTALL_PREFIX} \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_LINK_DEPENDS_NO_SHARED=ON \
        -DENABLE_OMP=ON \
        -DENABLE_SINGLE_PRECISION=OFF \
    && cmake --build /build/ecland-build \
    && cmake --install /build/ecland-build

# ============================================================
# Stage 2: Runtime
# ============================================================
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

# Install only runtime dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
        gfortran \
        libopenmpi3t64 \
        openmpi-bin \
        libnetcdff7 \
        libnetcdf19 \
        libgomp1 \
        python3 \
        python3-netcdf4 \
        bash \
        ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# Copy the installed ecLand tree
COPY --from=builder /opt/ecland /opt/ecland

# Copy default namelists into the image
COPY namelists /opt/ecland/namelists

# Set up environment
ENV ecland_ROOT=/opt/ecland
ENV PATH="/opt/ecland/bin:${PATH}"
ENV LD_LIBRARY_PATH="/opt/ecland/lib"

# MPI settings for container use
ENV OMPI_ALLOW_RUN_AS_ROOT=1
ENV OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
ENV OMPI_MCA_btl_vader_single_copy_mechanism=none

# ecLand runtime defaults
ENV DR_HOOK_ASSERT_MPI_INITIALIZED=0
ENV MBX_SIZE=150000000
ENV MPL_MBX_SIZE=150000000

# Create data mount points
RUN mkdir -p /data/input /data/output /data/work

WORKDIR /data

ENTRYPOINT ["ecland-run-experiment"]
CMD ["--help"]

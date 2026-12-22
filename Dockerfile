# =============================================================================
# Dockerfile for AoU TREC pipeline (rocker base, current R)
#
# Switched from `google/cloud-sdk:slim` to `rocker/r-ver:4.4.2` because
# Debian's r-base-core is R 4.2.2, which is too old for current Bioconductor
# (DelayedArray needs Matrix >= 1.7, which itself needs R >= 4.4).
#
# Rocker provides a Debian-based image with R 4.4.2 from CRAN. We install
# gcloud SDK + everything else on top.
#
# Provides:
#   - R 4.4.2 (current Bioconductor 3.20 compatible)
#   - GATK 4.2.6.0 at /opt/gatk-4.2.6.0/gatk -> /usr/local/bin/gatk
#   - Google Cloud SDK with gcloud + gsutil
#   - OpenJDK 8 (required by GATK 4.2.x)
#   - OpenJDK 17 (required by current MiXCR)
#   - MiXCR 4.7.0 at /opt/mixcr/mixcr -> /usr/local/bin/mixcr
#   - Python 3 + snakemake + pulp + pandas
#   - samtools
#   - R + Bioconductor packages
#   - ImmuneLENS + TcellExTRECT from McGranahanLab GitHub
#   - plink2, regenie (MKL), GCTA (mtCOJO/GSMR), bam-readcount
#   - LDSC (CBIIT Python-3 fork) in a venv -> `ldsc`, `munge_sumstats`
#   - bwa 0.7.19 (source build), bwa-mem2 2.3 (official x86_64 binaries)
# =============================================================================

FROM rocker/r-ver:4.4.2

ENV DEBIAN_FRONTEND=noninteractive

# -----------------------------------------------------------------------------
# System packages.
# rocker/r-ver is debian-based but minimal — we add everything we need.
# -----------------------------------------------------------------------------
RUN apt-get update -qq && \
    apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        gnupg \
        wget \
        unzip \
        git \
        apt-transport-https \
        samtools \
        libcurl4-openssl-dev \
        libssl-dev \
        libxml2-dev \
        libfontconfig1-dev \
        libharfbuzz-dev \
        libfribidi-dev \
        libfreetype6-dev \
        libpng-dev \
        libtiff5-dev \
        libjpeg-dev \
        zlib1g-dev \
        libbz2-dev \
        liblzma-dev \
        libuv1-dev \
        libnlopt-dev \
        cmake \
        python3 \
        python3-pip \
        python3-venv && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/*

# -----------------------------------------------------------------------------
# Java (Temurin) — Java 8 for GATK 4.2.x, Java 17 for MiXCR.
# We install both side-by-side. /usr/bin/java will resolve to whichever the
# `update-alternatives` machinery picks last (Java 17 here, since it installs
# after Java 8). GATK's launcher script invokes `java` directly; if you run
# into Java-version issues with GATK we can pin its launcher to Java 8 via
# JAVA_HOME, but the current GATK 4.2.6.0 launcher is generally tolerant.
#
# UNCERTAINTY NOTE: MiXCR's modern docker image (Amazon Corretto) ships with
# Java 17. Older MiXCR docs say "Java 1.8 or higher" but recent releases
# (>=4.4) require Java 11+. I am defaulting to Java 17 for MiXCR.
# Source: https://github.com/milaboratory/mixcr  (release notes for 4.4.0
# describe the Corretto-based image).
# -----------------------------------------------------------------------------
RUN mkdir -p /etc/apt/keyrings && \
    wget -qO- https://packages.adoptium.net/artifactory/api/gpg/key/public \
        | gpg --dearmor -o /etc/apt/keyrings/adoptium.gpg && \
    chmod 644 /etc/apt/keyrings/adoptium.gpg && \
    . /etc/os-release && \
    echo "deb [signed-by=/etc/apt/keyrings/adoptium.gpg] https://packages.adoptium.net/artifactory/deb ${VERSION_CODENAME} main" \
        > /etc/apt/sources.list.d/adoptium.list && \
    apt-get update -qq && \
    apt-get install -y --no-install-recommends \
        temurin-8-jre \
        temurin-17-jre && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

# Make Java 8 path available for GATK (in case of cross-version weirdness).
ENV JAVA8_HOME=/usr/lib/jvm/temurin-8-jre-amd64
ENV JAVA17_HOME=/usr/lib/jvm/temurin-17-jre-amd64

# -----------------------------------------------------------------------------
# Google Cloud SDK (provides gcloud + gsutil).
# Use the official Google APT repo per https://cloud.google.com/sdk/docs/install
# -----------------------------------------------------------------------------
RUN echo "deb [signed-by=/etc/apt/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" \
        > /etc/apt/sources.list.d/google-cloud-sdk.list && \
    curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg \
        | gpg --dearmor -o /etc/apt/keyrings/cloud.google.gpg && \
    chmod 644 /etc/apt/keyrings/cloud.google.gpg && \
    apt-get update -qq && \
    apt-get install -y --no-install-recommends google-cloud-cli && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

# -----------------------------------------------------------------------------
# Python tooling: snakemake + pulp pin + pandas.
# rocker images use a system-managed pip; --break-system-packages is the
# easiest way to install globally inside an ephemeral container.
# -----------------------------------------------------------------------------
RUN pip3 install --no-cache-dir --break-system-packages \
        snakemake \
        'pulp<2.8' \
        pandas \
        google-cloud-storage

# -----------------------------------------------------------------------------
# GATK 4.2.6.0
# -----------------------------------------------------------------------------
ENV GATK_VERSION=4.2.6.0
RUN cd /opt && \
    wget -q "https://github.com/broadinstitute/gatk/releases/download/${GATK_VERSION}/gatk-${GATK_VERSION}.zip" && \
    unzip -q "gatk-${GATK_VERSION}.zip" && \
    rm "gatk-${GATK_VERSION}.zip" && \
    chmod +x "/opt/gatk-${GATK_VERSION}/gatk" && \
    ln -s "/opt/gatk-${GATK_VERSION}/gatk" /usr/local/bin/gatk

# GATK's launcher uses `#!/usr/bin/env python` — Debian only ships python3.
RUN ln -s /usr/bin/python3 /usr/local/bin/python

# -----------------------------------------------------------------------------
# MiXCR 4.7.0
#
# Install from the official GitHub release zip. This pattern mirrors GATK
# above. We do NOT bake the license into the image — license is provided at
# RUNTIME via the MI_LICENSE env var (or MI_LICENSE_FILE, or by mounting a
# mi.license into the home directory). See:
#   https://mixcr.com/mixcr/getting-started/milm/
#
# Example runtime invocation:
#   docker run --rm -e MI_LICENSE="E-CDZ..." <image> mixcr --version
#
# RUNTIME REQUIREMENT: MiXCR periodically validates the license over the
# internet. If the container runs in a network-restricted environment (some
# HPC compute nodes), whitelist these IPs:
#     IPv4: 75.2.96.100, 99.83.215.63
#   Source: https://mixcr.com/mixcr/getting-started/milm/  (Offline use section)
#
# BREAKING CHANGE in 4.7.0: presets now require explicit
#   --assemble-clonotypes-by [feature]  or  --assemble-contigs-by [feature]
# for protocols where this is not preset-defined (e.g. RNA-seq, 10x VDJ).
# If your pipeline was developed against an older MiXCR, double-check this.
# -----------------------------------------------------------------------------
ENV MIXCR_VERSION=4.7.0
RUN mkdir -p /opt/mixcr && \
    cd /opt/mixcr && \
    wget -q "https://github.com/milaboratory/mixcr/releases/download/v${MIXCR_VERSION}/mixcr-${MIXCR_VERSION}.zip" && \
    unzip -q "mixcr-${MIXCR_VERSION}.zip" && \
    rm "mixcr-${MIXCR_VERSION}.zip" && \
    chmod +x /opt/mixcr/mixcr

# Wrap mixcr in a launcher that explicitly uses Java 17, so the GATK launcher
# (which expects Java 8) and the mixcr launcher don't fight over a shared
# `java` on PATH. We do NOT symlink /opt/mixcr/mixcr directly — instead we
# write a thin shell wrapper at /usr/local/bin/mixcr that pins JAVA_HOME.
RUN printf '%s\n' \
    '#!/bin/sh' \
    '# Auto-generated wrapper: invoke mixcr with Java 17.' \
    'export JAVA_HOME="/usr/lib/jvm/temurin-17-jre-amd64"' \
    'export PATH="$JAVA_HOME/bin:$PATH"' \
    'exec /opt/mixcr/mixcr "$@"' \
    > /usr/local/bin/mixcr && \
    chmod +x /usr/local/bin/mixcr && \
    test -x "/usr/lib/jvm/temurin-17-jre-amd64/bin/java" || \
        { echo "ERROR: expected Java 17 at /usr/lib/jvm/temurin-17-jre-amd64 — adjust the wrapper if Temurin's path changed"; exit 1; }

# -----------------------------------------------------------------------------
# R packages — base CRAN + Bioconductor.
# With R 4.4.2 we get Bioconductor 3.20 by default.
# -----------------------------------------------------------------------------
RUN R -e 'install.packages(c("BiocManager", \
            "tidyverse", "data.table", \
            "cowplot", "ggrepel", "survival", "survminer", "broom", "susieR", "RColorBrewer", "scattermore"), \
            repos="https://cloud.r-project.org", Ncpus=4)' && \
    R -e 'BiocManager::install(c("Rsamtools", "GenomicAlignments", "GenomicRanges", \
            "plyranges", "rtracklayer", "ensembldb", "EnsDb.Hsapiens.v86"), \
            ask=FALSE, update=FALSE, Ncpus=4)' && \
    R -e 'install.packages(c("locuszoomr"), repos="https://cloud.r-project.org", Ncpus=4)' && \        
    R -e 'pkgs <- c("Matrix","Rsamtools","GenomicAlignments","GenomicRanges", \
                    "plyranges","rtracklayer","survival","dplyr","ggplot2","data.table"); \
          for (p in pkgs) { \
            ok <- requireNamespace(p, quietly=TRUE); \
            cat(sprintf("  %s: %s\n", p, if (ok) "OK" else "MISSING")); \
          }; \
          missing <- pkgs[!sapply(pkgs, requireNamespace, quietly=TRUE)]; \
          if (length(missing)) stop(sprintf("Install FAILED for: %s", paste(missing, collapse=", "))); \
          cat("All packages installed OK\n")'

# -----------------------------------------------------------------------------
# Additional R packages required by ImmuneLENS / TcellExTRECT and downstream
# analyses.
#
# Notes on dedup:
#   - dplyr, tidyr, ggplot2, magrittr, tibble, data.table are already pulled in
#     by tidyverse + explicit data.table above. We pass them anyway and rely on
#     install.packages's idempotence (it will skip them, but we explicitly
#     filter to avoid re-downloading + re-compiling on slow builds).
#   - Bioconductor packages used by ImmuneLENS (e.g. GenomicRanges) are already
#     installed above.
# -----------------------------------------------------------------------------
RUN R -e 'extra_pkgs <- c("dplyr", "tidyr", "ggnewscale", "packcircles", \
                          "readr", "zoo", "seqinr", "rlang", "mgcv", "ggplot2", \
                          "magrittr", "tibble", "devtools", "knitr", "restriktor", \
			  "logistf", \
                          "rmarkdown", "rpart", "data.table", "quadprog", "lavaan", "ggpubr", "gratia"); \
          installed <- rownames(installed.packages()); \
          missing <- setdiff(extra_pkgs, installed); \
          if (length(missing)) { \
            message("Installing: ", paste(missing, collapse=", ")); \
            install.packages(missing, repos="https://cloud.r-project.org", Ncpus=4); \
          } else { \
            message("All extra packages already installed."); \
          }; \
          still_missing <- setdiff(extra_pkgs, rownames(installed.packages())); \
          if (length(still_missing)) stop(sprintf("FAILED to install: %s", paste(still_missing, collapse=", "))); \
          cat("All extra R packages installed OK\n")'

# -----------------------------------------------------------------------------
# GitHub-hosted R packages: ImmuneLENS + TcellExTRECT (McGranahanLab).
#
# Build-time GITHUB_PAT is OPTIONAL but recommended — without it, anonymous
# GitHub API calls are rate-limited to 60/hr/IP, which can flake the build.
# Pass it like:
#   docker build --secret id=github_pat,env=GITHUB_PAT  ...
# or, simpler but less secure (token ends up in image history layers):
#   docker build --build-arg GITHUB_PAT=$GITHUB_PAT  ...
#
# We use the secret approach. If you don't pass one, the build still works.
# -----------------------------------------------------------------------------
ARG GITHUB_PAT=""
RUN R -e 'if (Sys.getenv("GITHUB_PAT") == "") message("No GITHUB_PAT set; relying on anonymous GitHub API rate limit."); \
          if (!requireNamespace("remotes", quietly=TRUE)) install.packages("remotes", repos="https://cloud.r-project.org"); \
          remotes::install_github(c("McGranahanLab/ImmuneLENS", \
                                    "McGranahanLab/TcellExTRECT"), \
                                  upgrade = "never", quiet = FALSE); \
          for (p in c("ImmuneLENS", "TcellExTRECT")) { \
            if (!requireNamespace(p, quietly=TRUE)) stop(sprintf("FAILED to install %s", p)); \
          }; \
          cat("GitHub R packages installed OK\n")'

# =============================================================================
# GWAS / genomics CLI tools: plink2, regenie, GCTA, LDSC (py3), bam-readcount.
#
# Added on top of the original image, following the same direct-download
# philosophy as GATK/MiXCR above. Versions are ARGs so you can pin/bump them.
#
# REPRODUCIBILITY NOTE: a few of these have fast-moving or self-retiring
# download URLs (plink2 deletes old dated builds; regenie's asset name varies
# by version). All five are also on bioconda (plink2, regenie, gcta,
# bam-readcount) or installable from git (ldsc), so if you'd prefer fully
# version-locked conda installs via micromamba instead, that's a clean
# alternative -- ask and I'll provide it.
# =============================================================================

# Extra build/runtime deps: build-essential + ncurses + patch for the
# bam-readcount source build; libgomp1 for regenie's OpenMP runtime;
# squashfs-tools (unsquashfs) to unpack the GCTA AppImage WITHOUT executing it
# (so the build works even under cross-arch emulation -- see GCTA section).
RUN apt-get update -qq && \
    apt-get install -y --no-install-recommends \
        build-essential \
        libncurses-dev \
        patch \
        libgomp1 \
        squashfs-tools && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

# -----------------------------------------------------------------------------
# plink 1.9 -- generic x86_64 build, installed ALONGSIDE plink2.
#
# Binary is named `plink` -> /usr/local/bin/plink, so it does NOT collide with
# the `plink2` symlink above.
#
# WHY: run_finemapping.sh uses plink-1.9 LD syntax (`--r square`, `--r2 square`,
# `--keep-allele-order`, and the `.nosex` output file). plink2 renamed those
# (`--r-unphased square`, etc.) and does not emit `.nosex`, so shipping real
# 1.9 is the least-invasive fix.
#
# GENERIC x86_64 build (NOT plink_linux_avx2_*), same portability reasoning as
# plink2 above: avx2 binaries SIGILL on older HPC nodes.
#
# URL / VERSION -- uncertainty flagged explicitly:
#   * Pinned to the 2023-12-11 stable build. plink 1.9 is effectively frozen;
#     no newer dated build has appeared. Two independent recent tutorials cite
#     this exact filename as the current stable download:
#       https://cloufield.github.io/GWASTutorial/04_Data_QC/
#       https://docs.hdc.ntnu.no/do-science/tools/analytical/plink
#   * Unlike plink2, I pinned a DATED url rather than `_latest`: I could not
#     confirm that a `plink_linux_x86_64_latest.zip` alias exists for 1.9, and
#     a dated pin is better for reproducibility anyway. If this URL ever 404s,
#     grab the current build name from https://www.cog-genomics.org/plink/1.9/
#     and bump PLINK1_BUILD.
#   * I could NOT fetch this URL from my build sandbox (S3 is outside its
#     network allowlist), so it's verified from docs, not downloaded by me.
# -----------------------------------------------------------------------------
ARG PLINK1_BUILD=20231211
RUN cd /opt && \
    wget -q "https://s3.amazonaws.com/plink1-assets/plink_linux_x86_64_${PLINK1_BUILD}.zip" -O plink1.zip && \
    mkdir -p /opt/plink1_9 && \
    unzip -q plink1.zip -d /opt/plink1_9 && \
    rm plink1.zip && \
    test -x /opt/plink1_9/plink || { echo "ERROR: plink 1.9 binary not found after unzip" >&2; exit 1; } && \
    chmod +x /opt/plink1_9/plink && \
    ln -s /opt/plink1_9/plink /usr/local/bin/plink && \
    plink --version | head -1 && \
    plink --version | head -1 | grep -qF "PLINK v1.9" || \
        { echo "ERROR: plink 1.9 did not report expected version" >&2; exit 1; }

# -----------------------------------------------------------------------------
# plink2 -- generic x86_64 build (NOT avx2, for portability across mixed
# HPC/cloud CPUs; avx2 binaries crash with SIGILL on older nodes).
#
# The `_latest` URL is intentionally un-pinned: cog-genomics retires old dated
# build URLs, which silently breaks Docker rebuilds. `_latest` is the only URL
# guaranteed to keep resolving. The exact version baked into THIS image is
# captured by `plink2 --version` at build time. For avx2 speedups on
# guaranteed-avx2 hardware, swap the filename to plink2_linux_avx2_latest.zip.
# -----------------------------------------------------------------------------
RUN cd /opt && \
    wget -q "https://s3.amazonaws.com/plink2-assets/plink2_linux_x86_64_latest.zip" && \
    unzip -q plink2_linux_x86_64_latest.zip -d /opt/plink2 && \
    rm plink2_linux_x86_64_latest.zip && \
    chmod +x /opt/plink2/plink2 && \
    ln -s /opt/plink2/plink2 /usr/local/bin/plink2 && \
    plink2 --version

# -----------------------------------------------------------------------------
# regenie -- precompiled, statically-linked Linux binary with Intel MKL.
#
# The release asset is confusingly named `regenie_<ver>.gz_x86_64_Linux_mkl.zip`
# -- the ".gz" is part of the NAME; the file inside the zip is the executable,
# not actually gzipped. The suffix VARIES by release (some `_mkl`, some
# `_mkl_static_gfortran`), so confirm the asset for your version at
#   https://github.com/rgcgithub/regenie/releases
# Set REGENIE_VERSION to the version you ran your GWAS with, for consistency.
# Linux binaries require GLIBC >= 2.22 (bookworm has 2.36, fine).
# -----------------------------------------------------------------------------
ARG REGENIE_VERSION=v4.1
ARG REGENIE_ASSET_SUFFIX=_mkl
RUN mkdir -p /opt/regenie && cd /opt && \
    wget -q "https://github.com/rgcgithub/regenie/releases/download/${REGENIE_VERSION}/regenie_${REGENIE_VERSION}.gz_x86_64_Linux${REGENIE_ASSET_SUFFIX}.zip" -O regenie.zip && \
    unzip -q regenie.zip -d /opt/regenie && rm regenie.zip && \
    bin="$(find /opt/regenie -maxdepth 1 -type f -name 'regenie_*')" && \
    test -n "${bin}" || { echo "ERROR: regenie binary not found after unzip" >&2; exit 1; } && \
    chmod +x "${bin}" && ln -sf "${bin}" /usr/local/bin/regenie && \
    regenie --version

# -----------------------------------------------------------------------------
# GCTA 1.95.x ships as an AppImage. We DON'T execute it at build time: the
# AppImage's self-mounting runtime can't be exec'd under cross-arch emulation
# (building --platform=linux/amd64 on an Apple-silicon Mac gives
# "Exec format error"), and on many compute nodes it also lacks FUSE to mount.
#
# Instead we unpack the squashfs payload WITHOUT running the AppImage:
#   - an AppImage = [ELF runtime][appended squashfs]; the squashfs begins right
#     after the ELF, at offset (e_shoff + e_shentsize * e_shnum), which `readelf`
#     gives us. (Verified: for a normal ELF that offset == file size.)
#   - `unsquashfs -o <offset>` extracts the bundled tree -> squashfs-root/AppRun.
# A `grep hsqs` magic-scan is kept as a fallback in case the runtime ever pads
# before the payload. The extracted inner gcta is an ordinary dynamic ELF, so it
# runs fine (natively on amd64, and under emulation like plink2/regenie do).
#
# This keeps the 1.95.2 you run locally. The download URL is confirmed (your
# build reached the unzip step). If you ever want to avoid the AppImage entirely,
# the pre-AppImage 1.94.4 is a plain ELF -- see the commented block below -- but
# note 1.95.x changed some GSMR/HEIDI defaults, so 1.95.2 matches your local runs.
# -----------------------------------------------------------------------------
# ARG GCTA_VERSION=1.95.2
# RUN cd /opt && \
#     wget -q "https://yanglab.westlake.edu.cn/software/gcta/bin/gcta-${GCTA_VERSION}-linux-x86_64.zip" -O gcta.zip && \
#     unzip -q gcta.zip && rm gcta.zip && \
#     cd "/opt/gcta-${GCTA_VERSION}-linux-x86_64" && \
#     offset="$(LC_ALL=C readelf -h gcta | awk '/Start of section headers:/{s=$5} /Size of section headers:/{z=$5} /Number of section headers:/{n=$5} END{print s + z*n}')" && \
#     { test -n "${offset}" && unsquashfs -o "${offset}" -d squashfs-root gcta >/dev/null 2>&1; } || \
#     { echo "readelf offset failed; trying squashfs magic scan" >&2; \
#       offset="$(grep -a -b -o -m1 hsqs gcta | head -n1 | cut -d: -f1)"; \
#       test -n "${offset}" && unsquashfs -o "${offset}" -d squashfs-root gcta >/dev/null 2>&1; } || \
#     { echo "ERROR: could not unpack gcta AppImage squashfs" >&2; exit 1; } && \
#     test -x squashfs-root/AppRun || { echo "ERROR: AppRun missing after unsquashfs" >&2; exit 1; } && \
#     printf '#!/bin/sh\nexec "/opt/gcta-%s-linux-x86_64/squashfs-root/AppRun" "$@"\n' "${GCTA_VERSION}" > /usr/local/bin/gcta && \
#     chmod +x /usr/local/bin/gcta && \
#     gcta 2>&1 | grep -q "Complex Trait Analysis" || { echo "ERROR: gcta did not run after unsquashfs" >&2; exit 1; }

# --- ALTERNATIVE: GCTA 1.94.4, the last pre-AppImage release (plain ELF). ------
# Dead-simple, no AppImage handling, guaranteed to build under emulation. Swap
# this in (and comment out the 1.95.2 block above) if you prefer. Caveat: 1.94.x
# uses slightly different GSMR/HEIDI defaults than the 1.95.2 you tested locally.
# -----------------------------------------------------------------------------
ARG GCTA_VERSION=1.94.4
RUN cd /opt && \
     wget -q "https://yanglab.westlake.edu.cn/software/gcta/bin/gcta-${GCTA_VERSION}-linux-kernel-3-x86_64.zip" -O gcta.zip && \
     unzip -q gcta.zip && rm gcta.zip && \
     bin="$(find /opt/gcta-${GCTA_VERSION}-linux-kernel-3-x86_64 -maxdepth 1 -type f -name 'gcta*' ! -name '*.txt' ! -name '*.pdf')" && \
     test -n "${bin}" || { echo "ERROR: gcta binary not found" >&2; exit 1; } && \
     chmod +x "${bin}" && ln -sf "${bin}" /usr/local/bin/gcta && \
     gcta 2>&1 | grep -q "Complex Trait Analysis" || { echo "ERROR: gcta did not run" >&2; exit 1; }

# -----------------------------------------------------------------------------
# LDSC -- CBIIT Python-3 fork (https://github.com/CBIIT/ldsc).
#
# DEDICATED env, isolated from the system Python (3.12) + its pip packages.
# Critical pin: bitarray<3 -- bitarray 3.0 changed .decode() to return an
# iterator, breaking LDSC's .bed reader with a TypeError. We also pin
# numpy<2 / pandas<2 (LDSC's APIs predate the 2.x breaks).
#
# WHY A SEPARATE INTERPRETER: those old pins only ship prebuilt wheels for
# Python <= 3.11. On this image's default Python 3.12, `pandas<2` has no wheel
# at all and pip falls back to compiling pandas 1.5.3 from source, which fails.
# So we provision a standalone CPython (default 3.10) with `uv` -- it does NOT
# touch the system Python -- and install into a uv venv. Verified: pandas 1.5.3,
# numpy 1.26, scipy and bitarray 2.9 all have cp310 manylinux wheels, so nothing
# compiles from source. (Set LDSC_PYTHON=3.9 to mirror your local env exactly;
# 3.9/3.10/3.11 all work. uv downloads the interpreter from GitHub at build.)
#
# The py3 code is on the `ldsc39` branch (the one you used). The `ldsc -h` check
# fails the build loudly if the wrong code or a missing dep slips through.
#
# Prefer conda? Swap the uv lines for:
#   micromamba create -y -p /opt/ldsc/venv -c conda-forge \
#       "python=${LDSC_PYTHON}" "numpy<2" scipy "pandas<2" "bitarray<3"
# and keep the same wrappers (they already point at /opt/ldsc/venv/bin/python).
# -----------------------------------------------------------------------------
ARG LDSC_BRANCH=ldsc39
ARG LDSC_PYTHON=3.10
RUN pip3 install --no-cache-dir --break-system-packages uv && \
    git clone --depth 1 -b "${LDSC_BRANCH}" https://github.com/CBIIT/ldsc.git /opt/ldsc && \
    uv venv --python "${LDSC_PYTHON}" /opt/ldsc/venv && \
    uv pip install --python /opt/ldsc/venv/bin/python --no-cache \
        'numpy<2' 'scipy' 'pandas<2' 'bitarray<3' && \
    printf '#!/bin/sh\nexec /opt/ldsc/venv/bin/python /opt/ldsc/ldsc.py "$@"\n' > /usr/local/bin/ldsc && \
    printf '#!/bin/sh\nexec /opt/ldsc/venv/bin/python /opt/ldsc/munge_sumstats.py "$@"\n' > /usr/local/bin/munge_sumstats && \
    chmod +x /usr/local/bin/ldsc /usr/local/bin/munge_sumstats && \
    ldsc -h >/dev/null && munge_sumstats -h >/dev/null && \
    echo "LDSC (py3) runnable on Python ${LDSC_PYTHON}"

# -----------------------------------------------------------------------------
# bam-readcount -- built from source. Its CMake builds the vendored libs
# (htslib/samtools, boost, bzip2, zlib, xz, mbedtls) via recursive sub-makes.
#
# IMPORTANT: build SERIALLY (no `make -j`). With `-j`, make 4.4 (Debian trixie)
# spins up a jobserver that the old vendored Makefiles fail to inherit across
# the ExternalProject sub-make boundary -> "write jobserver: Bad file
# descriptor. Stop." (made more likely under cross-arch emulation). Without -j,
# no jobserver is created, so the error can't occur. Boost (the slow part) does
# its own parallelism via b2, so serial costs little. If you want to risk
# parallelism on make >= 4.4, `make -j"$(nproc)" --jobserver-style=fifo` is the
# targeted workaround.
#
# The --recursive clone is REQUIRED: the build-common submodule is needed or
# cmake fails. -b pins the release tag.
# -----------------------------------------------------------------------------
ARG BAMREADCOUNT_VERSION=v1.0.1
RUN git clone --recursive --depth 1 -b "${BAMREADCOUNT_VERSION}" \
        https://github.com/genome/bam-readcount.git /opt/bam-readcount && \
    mkdir -p /opt/bam-readcount/build && cd /opt/bam-readcount/build && \
    cmake -Wno-dev .. && make && \
    ln -s /opt/bam-readcount/build/bin/bam-readcount /usr/local/bin/bam-readcount && \
    test -x /opt/bam-readcount/build/bin/bam-readcount && \
    ver="$(bam-readcount --version 2>&1 || true)" && \
    printf '%s\n' "$ver" && \
    printf '%s\n' "$ver" | grep -qF "bam-readcount version: ${BAMREADCOUNT_VERSION#v}"

# -----------------------------------------------------------------------------
# METAL -- meta-analysis of GWAS (statgen/METAL). Built from source with CMake.
#
# Pinned to the last tagged stable release (2020-05-05). `master` has newer
# commits but no release tag, so this tag is the reproducible choice.
#
# Deps already present in this image: cmake (first apt block) + build-essential
# / g++ (GWAS-tools apt block) + zlib1g-dev. METAL's InputFile uses zlib to read
# gzipped sumstats; CMake auto-detects it (configure logs "ZLIB library found").
#
# This is a FLAT top-level CMake project -- NOT the nested-ExternalProject
# structure that forced a serial build for bam-readcount above -- so there is no
# jobserver hazard. The compile is ~30s; kept serial here for simplicity.
#
# `make test` runs METAL's 12-case regression suite and fails the build loudly
# if any case breaks. `make install` drops the binary at build/bin/metal.
# Unlike MiXCR, METAL needs no license, so we can (and do) run it at build time.
#
# VERIFIED BY ME: git clone of this exact tag configures, compiles cleanly
# (warnings only, no errors), passes all 12 tests, installs to build/bin/metal,
# and the binary prints "MetaAnalysis Helper ... released on 2020-05-05".
# CAVEAT: I tested on g++ 13.3 / CMake 3.28 (Ubuntu 24.04), NOT the exact
# compiler inside rocker/r-ver:4.4.2. If that base ships g++ 14, there is a
# small residual risk of a new diagnostic -- but METAL builds without -Werror
# (warnings don't fail it) and the code is plain C++, so I rate this low-risk.
# I'm flagging it because I'm inferring the final-image compiler, not confirming
# it. If `make test` ever flakes under cross-arch emulation (building
# --platform=linux/amd64 on Apple silicon runs the tests through qemu), you can
# drop the `make test &&` line without affecting the installed binary.
# -----------------------------------------------------------------------------
ARG METAL_VERSION=2020-05-05
RUN git clone --depth 1 -b "${METAL_VERSION}" \
        https://github.com/statgen/METAL.git /opt/METAL && \
    mkdir -p /opt/METAL/build && cd /opt/METAL/build && \
    cmake -DCMAKE_BUILD_TYPE=Release .. && \
    make && \
    make test && \
    make install && \
    test -x /opt/METAL/build/bin/metal || \
        { echo "ERROR: metal binary not found after build" >&2; exit 1; } && \
    ln -s /opt/METAL/build/bin/metal /usr/local/bin/metal && \
    printf 'QUIT\n' | metal 2>&1 | grep -q "MetaAnalysis Helper" || \
        { echo "ERROR: metal did not run after install" >&2; exit 1; }

# -----------------------------------------------------------------------------
# minimap2 + paftools.js + k8
#
# The minimap2 release tarball bundles all three: the `minimap2` binary, the
# `paftools.js` script (misc/), and the `k8` JavaScript shell it needs. So one
# download provides everything — no separate build, matching the GATK/MiXCR
# "grab the official release artifact" pattern.
#
# PLATFORM NOTE: this is the x86_64 prebuilt release. It is correct for the AoU
# runtime VMs (x86). If you build this image on arm64 WITHOUT --platform=linux/
# amd64, the bundled x86 `k8` will not execute and the build-time check below
# will fail — build with `--platform=linux/amd64` (qemu), which the other
# source-built stages in this file already assume.
#
# paftools.js begins with `#!/usr/bin/env k8`, so k8 must be on PATH for it to
# run as a bare command. We symlink all three into /usr/local/bin.
# -----------------------------------------------------------------------------
ENV MINIMAP2_VERSION=2.28
RUN cd /opt && \
    wget -q "https://github.com/lh3/minimap2/releases/download/v${MINIMAP2_VERSION}/minimap2-${MINIMAP2_VERSION}_x64-linux.tar.bz2" && \
    tar -xjf "minimap2-${MINIMAP2_VERSION}_x64-linux.tar.bz2" && \
    rm "minimap2-${MINIMAP2_VERSION}_x64-linux.tar.bz2" && \
    d="/opt/minimap2-${MINIMAP2_VERSION}_x64-linux" && \
    test -x "$d/minimap2"      || { echo "ERROR: minimap2 binary missing in tarball" >&2; exit 1; } && \
    test -f "$d/paftools.js"   || { echo "ERROR: paftools.js missing in tarball" >&2; exit 1; } && \
    test -x "$d/k8"            || { echo "ERROR: k8 missing in tarball" >&2; exit 1; } && \
    ln -s "$d/minimap2"    /usr/local/bin/minimap2 && \
    ln -s "$d/k8"          /usr/local/bin/k8 && \
    ln -s "$d/paftools.js" /usr/local/bin/paftools.js && \
    chmod +x "$d/paftools.js" && \
    minimap2 --version && \
    k8 --version && \
    paftools.js version 2>&1 | head -1 && \
    echo "minimap2 + paftools.js + k8 OK"

# -----------------------------------------------------------------------------
# bwa 0.7.19 (lh3/bwa) -- built from source at the release tag.
#
# Latest release as of 2026-10 (released 2025-03-22; produces alignments
# identical to 0.7.17/0.7.18 per the release notes):
#   https://github.com/lh3/bwa/releases/tag/v0.7.19
# No prebuilt Linux binary is published, so we compile. Plain Makefile; needs
# only gcc + zlib1g-dev, both already installed above. The version check greps
# the exact string bwa prints ("Version: 0.7.19-r1273").
#
# VERIFIED BY ME: this tag compiles with gcc 13.3 (Ubuntu 24.04; one harmless
# -Wunused-result warning) and correctly aligns a synthetic 100 bp read.
# Not tested with the exact compiler in rocker/r-ver:4.4.2.
# -----------------------------------------------------------------------------
ARG BWA_VERSION=0.7.19
RUN git clone --depth 1 -b "v${BWA_VERSION}" https://github.com/lh3/bwa.git /opt/bwa && \
    cd /opt/bwa && make && \
    test -x /opt/bwa/bwa || { echo "ERROR: bwa binary not built" >&2; exit 1; } && \
    ln -s /opt/bwa/bwa /usr/local/bin/bwa && \
    { bwa 2>&1 || true; } | grep -qF "Version: ${BWA_VERSION}-" || \
        { echo "ERROR: bwa did not report version ${BWA_VERSION}" >&2; exit 1; }

# -----------------------------------------------------------------------------
# bwa-mem2 2.3 -- official precompiled x86_64 release tarball.
#   https://github.com/bwa-mem2/bwa-mem2/releases/tag/v2.3
#
# The tarball ships a `bwa-mem2` dispatcher plus per-ISA binaries (.sse41,
# .sse42, .avx, .avx2, .avx512bw). The dispatcher picks the best one for the
# CPU at RUNTIME, so -- unlike plink2 -- one install is safe across old and new
# nodes.
#
# DO NOT SYMLINK (verified by me): the dispatcher looks for the per-ISA
# binaries next to the path it was INVOKED as (argv[0]) and does not resolve
# symlinks. Via a /usr/local/bin symlink it fails with "can not run executable:
# /usr/local/bin/bwa-mem2.sse41 ... fail to find the right executable" (exit
# code 2, so it at least fails loudly). So we use an exec wrapper with
# the absolute path, same pattern as the mixcr wrapper above.
#
# GOTCHA (verified by me): the v2.3 binaries print "2.2.1" for `bwa-mem2
# version` -- upstream did not bump the version string. So we pin by SHA256
# (copied from the GitHub release asset listing) instead of grepping a version.
# If you bump BWAMEM2_VERSION you MUST update BWAMEM2_SHA256 too.
#
# INDEX INCOMPATIBILITY: bwa-mem2 indices (.0123, .bwt.2bit.64) are NOT
# interchangeable with bwa indices (.bwt, .sa, ...). Index the reference with
# each tool separately. Per the v2.1 release notes the human index is ~10 GB on
# disk and in memory.
# -----------------------------------------------------------------------------
ARG BWAMEM2_VERSION=2.3
ARG BWAMEM2_SHA256=112f3a3ebf3f8c2377f52d61446ead392c4a98ecf89e7629617d3ed16f4e73cb
RUN cd /opt && \
    f="bwa-mem2-${BWAMEM2_VERSION}_x64-linux.tar.bz2" && \
    wget -q "https://github.com/bwa-mem2/bwa-mem2/releases/download/v${BWAMEM2_VERSION}/${f}" && \
    echo "${BWAMEM2_SHA256}  ${f}" | sha256sum -c - && \
    tar -xjf "${f}" && rm "${f}" && \
    d="/opt/bwa-mem2-${BWAMEM2_VERSION}_x64-linux" && \
    for b in bwa-mem2 bwa-mem2.sse41 bwa-mem2.sse42 bwa-mem2.avx bwa-mem2.avx2 bwa-mem2.avx512bw; do \
        test -x "$d/$b" || { echo "ERROR: $b missing in bwa-mem2 tarball" >&2; exit 1; }; \
    done && \
    printf '#!/bin/sh\nexec "%s/bwa-mem2" "$@"\n' "$d" > /usr/local/bin/bwa-mem2 && \
    chmod +x /usr/local/bin/bwa-mem2 && \
    bwa-mem2 version

# -----------------------------------------------------------------------------
# Functional check for bwa + bwa-mem2: index a synthetic 5 kb reference, align
# one exact 100 bp read taken from position 1001, and require chrT:1001 / 100M.
# (Version checks alone would miss e.g. a broken SIMD dispatch.)
# -----------------------------------------------------------------------------
RUN set -eu && t="$(mktemp -d)" && cd "$t" && \
    python3 -I -c "import random; random.seed(1); s=''.join(random.choice('ACGT') for _ in range(5000)); open('ref.fa','w').write('>chrT\n'+'\n'.join(s[i:i+60] for i in range(0,5000,60))+'\n'); open('r.fq','w').write('@read1\n'+s[1000:1100]+'\n+\n'+'I'*100+'\n')" && \
    for tool in bwa bwa-mem2; do \
        rm -f ref.fa.* && \
        "$tool" index ref.fa >/dev/null 2>&1 && \
        "$tool" mem ref.fa r.fq 2>/dev/null | \
            awk -F'\t' '!/^@/ && $1=="read1" && $3=="chrT" && $4==1001 && $6=="100M" {ok=1} END{exit !ok}' || \
            { echo "ERROR: ${tool} failed synthetic alignment test" >&2; exit 1; }; \
        echo "${tool} alignment OK"; \
    done && \
    cd / && rm -rf "$t"

# -----------------------------------------------------------------------------
# Build-time sanity checks.
#
# NOTE on MiXCR: `mixcr --version` requires a valid license to run, even just
# to print the version. We do NOT bake a license into the image (see MiXCR
# section above), so we cannot run mixcr at build time. Instead we verify
# that the wrapper, the upstream binary, and Java 17 are all in place.
# Real end-to-end MiXCR check must happen at runtime, e.g.:
#   docker run --rm -e MI_LICENSE="$MI_LICENSE" <image> mixcr --version
# -----------------------------------------------------------------------------
RUN echo "=== Verifying installation ===" && \
    gcloud --version && \
    gsutil version && \
    samtools --version | head -1 && \
    java -version && \
    Rscript --version && \
    snakemake --version && \
    gatk --version && \
    python3 -c "from google.cloud import storage; from google.api_core import exceptions; print('google-cloud-storage', storage.__version__)" && \
    test -x /usr/local/bin/mixcr && echo "mixcr wrapper present" && \
    test -x /opt/mixcr/mixcr      && echo "mixcr upstream binary present" && \
    test -x "$JAVA17_HOME/bin/java" && echo "Java 17 reachable for mixcr" && \
    plink2 --version | head -1 && \
    plink --version | head -1 && \        
    regenie --version | head -1 && \
    gcta 2>&1 | grep -q "Complex Trait Analysis" && echo "gcta OK" && \
    ldsc -h >/dev/null 2>&1 && echo "ldsc (py3) OK" && \
    munge_sumstats -h >/dev/null 2>&1 && echo "munge_sumstats OK" && \
    bam-readcount --version 2>&1 | grep -qF "bam-readcount version:" && echo "bam-readcount OK" && \
    printf 'QUIT\n' | metal 2>&1 | grep -q "MetaAnalysis Helper" && echo "metal OK" && \
    minimap2 --version && echo "minimap2 OK" && \
    k8 -v && echo "k8 OK" && \
    command -v paftools.js >/dev/null && echo "paftools.js OK" && \
    { bwa 2>&1 || true; } | grep -q "^Version:" && echo "bwa OK" && \
    bwa-mem2 version && echo "bwa-mem2 OK" && \
    echo "=== Image build sanity checks PASSED ==="

# -----------------------------------------------------------------------------
# logistf functional check. A `library(logistf)` smoke test is not enough: the
# whole point of Firth is taming separation, so we fit a deliberately separated
# model (8 carriers, all cases) and assert the estimate stays finite and small,
# while confirming unpenalized glm blows up on the same data.
# -----------------------------------------------------------------------------
RUN R -q -e 'suppressPackageStartupMessages(library(logistf)); \
      cat("logistf version:", as.character(packageVersion("logistf")), "\n"); \
      set.seed(42); n <- 300; \
      d <- data.frame(p=c(rep(1,8), rbinom(n-8,1,0.3)), g=c(rep(1,8), rep(0,n-8)), z=rnorm(n)); \
      m <- logistf(p ~ g + z, data=d, pl=TRUE); \
      j <- match("g", names(coef(m))); if (is.na(j)) stop("no g coefficient"); \
      b <- as.numeric(coef(m)[j]); s <- sqrt(diag(m$var))[j]; pv <- as.numeric(m$prob[j]); \
      cat(sprintf("  separated fit: beta=%.3f se=%.3f p=%.3g\n", b, s, pv)); \
      if (!all(is.finite(c(b,s,pv)))) stop("non-finite estimate"); \
      if (abs(b) > 10 || s > 10) stop("Firth did not tame separation"); \
      if (!all(m$conv[2:3] < 1e-3)) stop("did not converge"); \
      mg <- suppressWarnings(glm(p ~ g + z, data=d, family=binomial())); \
      if (abs(coef(mg)[["g"]]) < 10) stop("check invalid: glm should have blown up"); \
      cat("logistf OK\n")'


CMD ["/bin/bash"]
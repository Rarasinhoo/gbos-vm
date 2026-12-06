FROM debian:trixie
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    clang-19 lld-19 llvm-19 make bc bison flex libssl-dev libelf-dev python3 python3-pyelftools libdw-dev zlib1g-dev dwarves cpio kmod git ca-certificates xz-utils \
 && rm -rf /var/lib/apt/lists/* \
 && for t in clang ld.lld llvm-ar llvm-nm llvm-objcopy llvm-objdump llvm-readelf llvm-strip; do ln -s /usr/bin/$t-19 /usr/local/bin/$t; done

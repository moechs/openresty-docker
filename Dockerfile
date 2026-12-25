# syntax=docker/dockerfile:1
# Dockerfile - alpine
# https://github.com/moechs/openresty-docker
# Official
# https://github.com/openresty/docker-openresty

ARG RESTY_IMAGE_BASE="alpine"
ARG RESTY_IMAGE_TAG="3.25.1"

FROM ${RESTY_IMAGE_BASE}:${RESTY_IMAGE_TAG} AS builder

ARG TZ=Asia/Shanghai

# Docker Build Arguments
ARG RESTY_VERSION="1.31.9.1"

ARG RESTY_OPENSSL_VERSION="3.5.10"
ARG RESTY_OPENSSL_PATCH_VERSION="3.5.5"
ARG RESTY_OPENSSL_URL_BASE="https://github.com/openssl/openssl/releases/download/openssl-${RESTY_OPENSSL_VERSION}"
# LEGACY:  "https://www.openssl.org/source/old/1.1.1"
ARG RESTY_OPENSSL_BUILD_OPTIONS="enable-camellia enable-seed enable-rfc3779 enable-cms enable-md2 enable-rc5 \
        enable-weak-ssl-ciphers enable-ssl3 enable-ssl3-method enable-md2 enable-ktls enable-fips \
        "

ARG RESTY_PCRE_VERSION="10.50"
ARG RESTY_PCRE_SHA256="6b82c13aec938cc8187e31d067277160ebd2262524c3ecd2dbf392511d623e4d"
ARG RESTY_PCRE_BUILD_OPTIONS="--enable-jit --enable-pcre2grep-jit --disable-bsr-anycrlf --disable-coverage --disable-ebcdic --disable-fuzz-support \
    --disable-jit-sealloc --disable-never-backslash-C --enable-newline-is-lf --enable-pcre2-8 --enable-pcre2-16 --enable-pcre2-32 \
    --enable-pcre2grep-callout --enable-pcre2grep-callout-fork --disable-pcre2grep-libbz2 --disable-pcre2grep-libz --disable-pcre2test-libedit \
    --enable-percent-zt --disable-rebuild-chartables --enable-shared --disable-static --disable-silent-rules --enable-unicode --disable-valgrind \
    "
ARG RESTY_PCRE_OPTIONS="--with-pcre-jit"
ARG RESTY_J="1"


ARG RESTY_LUAJIT_OPTIONS="--with-luajit-xcflags='-DLUAJIT_NUMMODE=2 -DLUAJIT_ENABLE_LUA52COMPAT'"

ARG NGINX_SUBSTITUTIONS=e12e965ac1837ca709709f9a26f572a54d83430e
ARG NGINX_VTS_VERSION=0.2.7
ARG GEOIP2_VERSION=a607a41a8115fecfc05b5c283c81532a3d605425
ARG MODSECURITY_VERSION=1.0.6
ARG MODSECURITY_LIB_VERSION=v3.0.19
ARG OWASP_MODSECURITY_CRS_VERSION=v4.32.0

ARG RESTY_CONFIG_OPTIONS="\
    --sbin-path=/usr/sbin/nginx \
    --conf-path=/etc/nginx/nginx.conf \
    --modules-path=/usr/local/openresty/nginx/modules/ \
    --error-log-path=/var/log/openresty/error.log \
    --pid-path=/var/run/openresty/nginx.pid \
    --lock-path=/var/run/openresty/nginx.lock \
    --http-client-body-temp-path=/var/cache/openresty/client_body_temp/ \
    --http-fastcgi-temp-path=/var/cache/openresty/fastcgi_temp/ \
    --http-uwsgi-temp-path=/var/cache/openresty/uwsgi_temp/ \
    --http-scgi-temp-path=/var/cache/openresty/scgi_temp/ \
    --http-proxy-temp-path=/var/cache/openresty/proxy_temp/ \
    --with-compat \
    --with-file-aio \
    --with-http_addition_module \
    --with-http_auth_request_module \
    --with-http_dav_module \
    --with-http_flv_module \
    --with-http_geoip_module=dynamic \
    --with-http_gunzip_module \
    --with-http_gzip_static_module \
    --with-http_image_filter_module=dynamic \
    --with-http_mp4_module \
    --with-http_random_index_module \
    --with-http_realip_module \
    --with-http_secure_link_module \
    --with-http_slice_module \
    --with-http_ssl_module \
    --with-http_stub_status_module \
    --with-http_sub_module \
    --with-http_v2_module \
    --with-http_v3_module \
    --with-http_xslt_module=dynamic \
    --with-ipv6 \
    --with-mail \
    --with-mail_ssl_module \
    --with-md5-asm \
    --with-sha1-asm \
    --with-stream \
    --with-stream_ssl_module \
    --with-stream_ssl_preread_module \
    --with-threads \
    "

ARG RESTY_CONFIG_OPTIONS_MORE="\
    --add-module=ngx_http_substitutions_filter_module-${NGINX_SUBSTITUTIONS} \
    --add-dynamic-module=ngx_http_geoip2_module-${GEOIP2_VERSION} \
    --add-dynamic-module=ngx_brotli \
    --add-dynamic-module=nginx-sticky-module-ng \
    --add-dynamic-module=ModSecurity-nginx-${MODSECURITY_VERSION} \
    --add-dynamic-module=nginx-module-vts-${NGINX_VTS_VERSION} \
    "

ARG LUA_RESTY_PACKAGES="\
    anjia0532/lua-resty-redis-util \
    bungle/lua-resty-jq \
    bungle/lua-resty-prettycjson \
    bungle/lua-resty-session \
    bungle/lua-resty-template \
    bungle/lua-resty-validation \
    cdbattags/lua-resty-jwt \
    cloudflare/lua-resty-cookie \
    fffonion/lua-resty-acme \
    fffonion/lua-resty-openssl \
    knyar/nginx-lua-prometheus \
    ledgetech/lua-resty-http \
    thibaultcha/lua-resty-mlcache \
    xiangnanscu/lua-resty-ipmatcher \
    xiaooloong/lua-resty-iconv \
    "

# These are not intended to be user-specified
ARG _RESTY_CONFIG_DEPS="--with-pcre \
    --with-cc-opt='-DNGX_LUA_ABORT_AT_PANIC -I/usr/local/openresty/pcre2/include -I/usr/local/openresty/openssl3/include -I/usr/local/modsecurity/include' \
    --with-ld-opt='-L/usr/local/openresty/pcre2/lib -L/usr/local/openresty/openssl3/lib -L/usr/local/modsecurity/lib -Wl,-rpath,/usr/local/openresty/pcre2/lib:/usr/local/openresty/openssl3/lib:/usr/local/modsecurity/lib' \
    "

ENV TZ=${TZ}
# Add additional binaries into PATH for convenience
ENV PATH=$PATH:/usr/local/openresty/luajit/bin:/usr/local/openresty/nginx/sbin:/usr/local/openresty/bin

ENV PKG_CONFIG_PATH=/usr/local/openresty/luajit/lib/pkgconfig:/usr/local/openresty/pcre2/lib/pkgconfig:/usr/local/modsecurity/lib/pkgconfig:/usr/local/lib/pkgconfig:/usr/local/share/pkgconfig:/usr/lib/pkgconfig:/usr/share/pkgconfig

# Add LuaRocks paths
# If OpenResty changes, these may need updating:
#    /usr/local/openresty/bin/resty -e 'print(package.path)'
#    /usr/local/openresty/bin/resty -e 'print(package.cpath)'
ENV LUA_PATH="/etc/nginx/lua/?.ljbc;/usr/local/openresty/site/lualib/?.ljbc;/usr/local/openresty/site/lualib/?/init.ljbc;/usr/local/openresty/lualib/?.ljbc;/usr/local/openresty/lualib/?/init.ljbc;/etc/nginx/lua/?.lua;/usr/local/openresty/site/lualib/?.lua;/usr/local/openresty/site/lualib/?/init.lua;/usr/local/openresty/lualib/?.lua;/usr/local/openresty/lualib/?/init.lua;./?.lua;/usr/local/openresty/luajit/share/luajit-2.1/?.lua;/usr/local/share/lua/5.1/?.lua;/usr/local/share/lua/5.1/?/init.lua;/usr/local/openresty/luajit/share/lua/5.1/?.lua;/usr/local/openresty/luajit/share/lua/5.1/?/init.lua"
ENV LUA_CPATH="/etc/nginx/lua/?.so;/usr/local/openresty/site/lualib/?.so;/usr/local/openresty/lualib/?.so;./?.so;/usr/local/lib/lua/5.1/?.so;/usr/local/openresty/luajit/lib/lua/5.1/?.so;/usr/local/lib/lua/5.1/loadall.so;/usr/local/openresty/luajit/lib/lua/5.1/?.so"

WORKDIR /tmp

# Split dependency builds into separate cached layers so that changes to
# Nginx patches, modules, or configs do not recompile OpenSSL/PCRE/ModSecurity.
RUN apk add --no-cache --virtual .build-deps \
        autoconf \
        automake \
        bash \
        build-base \
        binutils \
        coreutils \
        curl-dev \
        gawk \
        gd-dev \
        geoip-dev \
        git \
        libcurl \
        libmaxminddb-dev \
        libtool \
        libxml2 \
        libxslt-dev \
        linux-headers \
        lmdb \
        make \
        perl-dev \
        readline-dev \
        yajl-dev \
        zlib-dev \
        patch \
        libcap \
    && apk add --no-cache \
        bash \
        ca-certificates \
        curl \
        diffutils \
        dumb-init \
        gd \
        geoip \
        jq \
        libcurl \
        libgcc \
        libmaxminddb-libs \
        libstdc++ \
        libxslt \
        perl \
        tzdata \
        unzip \
        util-linux \
        wget \
        yajl \
        zlib \
    && git config --global --add core.compression -1

RUN curl -fSL --retry 3 --retry-delay 2 "${RESTY_OPENSSL_URL_BASE}/openssl-${RESTY_OPENSSL_VERSION}.tar.gz" -o openssl.tar.gz \
    && tar xzf openssl.tar.gz \
    && cd openssl-${RESTY_OPENSSL_VERSION} \
    && curl -fsSL --retry 3 --retry-delay 2 https://raw.githubusercontent.com/openresty/openresty/master/patches/openssl-${RESTY_OPENSSL_PATCH_VERSION}-sess_set_get_cb_yield.patch | patch -p1 \
    && ./config \
      shared zlib -g \
      --prefix=/usr/local/openresty/openssl3 \
      --libdir=lib \
      -Wl,-rpath,/usr/local/openresty/openssl3/lib \
      ${RESTY_OPENSSL_BUILD_OPTIONS} \
    && make -j${RESTY_J} \
    && make -j${RESTY_J} install_sw \
    && cd /tmp \
    && rm -rf openssl.tar.gz openssl-${RESTY_OPENSSL_VERSION}

RUN curl -fSL --retry 3 --retry-delay 2 "https://github.com/PCRE2Project/pcre2/releases/download/pcre2-${RESTY_PCRE_VERSION}/pcre2-${RESTY_PCRE_VERSION}.tar.gz" -o pcre2.tar.gz \
    && echo "${RESTY_PCRE_SHA256}  pcre2.tar.gz" | shasum -a 256 --check \
    && tar xzf pcre2.tar.gz \
    && cd pcre2-${RESTY_PCRE_VERSION} \
    && CFLAGS="-g -O3" ./configure \
        --prefix=/usr/local/openresty/pcre2 \
        --libdir=/usr/local/openresty/pcre2/lib \
        ${RESTY_PCRE_BUILD_OPTIONS} \
    && CFLAGS="-g -O3" make -j${RESTY_J} \
    && CFLAGS="-g -O3" make -j${RESTY_J} install \
    && cd /tmp \
    && rm -rf pcre2.tar.gz pcre2-${RESTY_PCRE_VERSION} \
    && git clone --depth=1 https://github.com/ssdeep-project/ssdeep \
    && cd ssdeep && ./bootstrap && ./configure && make && make install \
    && cd /tmp && rm -rf ssdeep

# Extract OpenResty and build LuaJIT before ModSecurity (which links against it).
RUN curl -fSL --retry 3 --retry-delay 2 https://openresty.org/download/openresty-${RESTY_VERSION}.tar.gz -o openresty.tar.gz \
    && tar xzf openresty.tar.gz \
    && rm -f openresty.tar.gz \
    && cd /tmp/openresty-${RESTY_VERSION}/bundle/LuaJIT-*/ \
    && make -j${RESTY_J} TARGET_STRIP=@: CCDEBUG=-g XCFLAGS='-DLUAJIT_NUMMODE=2 -DLUAJIT_ENABLE_LUA52COMPAT' CC=cc PREFIX=/usr/local/openresty/luajit \
    && make install PREFIX=/usr/local/openresty/luajit

RUN git clone --depth=1 --branch ${MODSECURITY_LIB_VERSION} https://github.com/owasp-modsecurity/ModSecurity.git \
    && cd ModSecurity/ \
    && git submodule update --init --recursive --depth=1 \
    && sed -i '115i LUA_CFLAGS=\"${LUA_CFLAGS} -DWITH_LUA_JIT_2_1\"' build/lua.m4 \
    && sed -i '117i AC_SUBST(LUA_CFLAGS)' build/lua.m4 \
    && sed -i '10i LUA_POSSIBLE_LIB_NAMES="luajit"' build/lua.m4 \
    && sh build.sh \
    && ./configure \
      --with-lua=/usr/local/openresty/luajit \
      --with-pcre2=/usr/local/openresty/pcre2 \
      --with-yajl=/usr \
      --disable-doxygen-doc \
      --disable-doxygen-html \
      --disable-examples \
    && make -j${RESTY_J} \
    && make -j${RESTY_J} install \
    && mkdir -p /etc/nginx/modsecurity \
    && cp unicode.mapping /etc/nginx/modsecurity/unicode.mapping \
    && cd /tmp \
    && rm -rf ModSecurity

# Nginx source patches, organized by upstream Nginx version
COPY patches/nginx/ /tmp/nginx-patches/

RUN cd /tmp/openresty-${RESTY_VERSION} \
    && curl -fSL --retry 3 --retry-delay 2 https://github.com/yaoweibin/ngx_http_substitutions_filter_module/archive/${NGINX_SUBSTITUTIONS}.tar.gz -o ngx_http_substitutions_filter_module-${NGINX_SUBSTITUTIONS}.tar.gz \
    && tar xzf ngx_http_substitutions_filter_module-${NGINX_SUBSTITUTIONS}.tar.gz \
    && rm -f ngx_http_substitutions_filter_module-${NGINX_SUBSTITUTIONS}.tar.gz \
    && curl -fSL --retry 3 --retry-delay 2 https://github.com/leev/ngx_http_geoip2_module/archive/${GEOIP2_VERSION}.tar.gz -o ngx_http_geoip2_module-${GEOIP2_VERSION}.tar.gz \
    && tar xzf ngx_http_geoip2_module-${GEOIP2_VERSION}.tar.gz \
    && rm -f ngx_http_geoip2_module-${GEOIP2_VERSION}.tar.gz \
    && curl -fSL --retry 3 --retry-delay 2 https://github.com/SpiderLabs/ModSecurity-nginx/archive/v${MODSECURITY_VERSION}.tar.gz -o ModSecurity-nginx-${MODSECURITY_VERSION}.tar.gz \
    && tar xzf ModSecurity-nginx-${MODSECURITY_VERSION}.tar.gz \
    && rm -f ModSecurity-nginx-${MODSECURITY_VERSION}.tar.gz \
    && sed -i 's#printf("hello")#msc_init()#g' ModSecurity-nginx-${MODSECURITY_VERSION}/config \
    && curl -fSL --retry 3 --retry-delay 2 https://github.com/vozlt/nginx-module-vts/archive/refs/tags/v${NGINX_VTS_VERSION}.tar.gz -o nginx-module-vts-${NGINX_VTS_VERSION}.tar.gz \
    && tar xzf nginx-module-vts-${NGINX_VTS_VERSION}.tar.gz \
    && rm -f nginx-module-vts-${NGINX_VTS_VERSION}.tar.gz \
    && git clone --depth=1 https://github.com/moechs/nginx-sticky-module-ng.git \
    && git clone --depth=1 https://github.com/google/ngx_brotli.git \
    && cd ngx_brotli \
    && git fetch --depth=1 origin 63ca02abdcf79c9e788d2eedcc388d2335902e52 \
    && git reset --hard FETCH_HEAD \
    && git submodule update --init --recursive --depth=1 \
    && cd /tmp/openresty-${RESTY_VERSION} \
    && nginx_version="$(printf '%s\n' "${RESTY_VERSION}" | cut -d. -f1-3)" \
    && nginx_src="$(find bundle -maxdepth 1 -type d -name 'nginx-*' -print -quit)" \
    && test -n "${nginx_src}" \
    && echo "Applying common Nginx patches" \
    && for patch_file in /tmp/nginx-patches/common/*.patch; do \
         [ -f "${patch_file}" ] || continue; \
         echo "Applying $(basename "${patch_file}")"; \
         patch --batch --forward -p1 -d "${nginx_src}" < "${patch_file}" \
           || { echo "ERROR: Failed to apply ${patch_file}" >&2; exit 1; }; \
       done \
    && patch_dir="/tmp/nginx-patches/${nginx_version}" \
    && if [ -d "${patch_dir}" ]; then \
         for patch_file in "${patch_dir}"/*.patch; do \
           [ -f "${patch_file}" ] || continue; \
           echo "Applying $(basename "${patch_file}")"; \
           patch --batch --forward -p1 -d "${nginx_src}" < "${patch_file}" \
             || { echo "ERROR: Failed to apply ${patch_file}" >&2; exit 1; }; \
         done; \
       fi \
    && sed -i 's#$ngx_prefix = "$prefix/nginx";#$ngx_prefix = "/etc/nginx";#g' configure \
    && echo ./configure -j${RESTY_J} ${_RESTY_CONFIG_DEPS} ${RESTY_CONFIG_OPTIONS} ${RESTY_CONFIG_OPTIONS_MORE} ${RESTY_LUAJIT_OPTIONS} ${RESTY_PCRE_OPTIONS} \
    && eval ./configure -j${RESTY_J} ${_RESTY_CONFIG_DEPS} ${RESTY_CONFIG_OPTIONS} ${RESTY_CONFIG_OPTIONS_MORE} ${RESTY_LUAJIT_OPTIONS} ${RESTY_PCRE_OPTIONS} \
    && make -j${RESTY_J} \
    && make -j${RESTY_J} install \
    && cd /tmp \
    && rm -rf /tmp/*

RUN sed -i 's#\\bopenresty/(\\d+(?:\\.\\d+){3})#\\b(?:openresty|OWS)/(\\d+(?:\\.\\d+){3})#' /usr/local/openresty/bin/opm \
    && grep -q 'OWS' /usr/local/openresty/bin/opm \
    && perl -c /usr/local/openresty/bin/opm \
    && for pkg in ${LUA_RESTY_PACKAGES};do opm get ${pkg};done \
    && mkdir -p /etc/nginx \
    && cd /etc/nginx/ \
    && git clone --depth=1 --branch ${OWASP_MODSECURITY_CRS_VERSION} https://github.com/coreruleset/coreruleset \
    && mv coreruleset owasp-modsecurity-crs && cd owasp-modsecurity-crs \
    && mv crs-setup.conf.example crs-setup.conf \
    && mv rules/REQUEST-900-EXCLUSION-RULES-BEFORE-CRS.conf.example rules/REQUEST-900-EXCLUSION-RULES-BEFORE-CRS.conf \
    && mv rules/RESPONSE-999-EXCLUSION-RULES-AFTER-CRS.conf.example rules/RESPONSE-999-EXCLUSION-RULES-AFTER-CRS.conf \
    && rm -rf .git* .*.yml *.md docs tests INSTALL KNOWN_BUGS LICENSE util/regression-tests \
    && rm -rf /etc/nginx/*_temp /etc/nginx/conf/* /etc/nginx/html \
        /usr/local/modsecurity/include \
        /usr/local/openresty/openssl3/include \
        /usr/local/openresty/pcre2/bin \
        /usr/local/openresty/pcre2/share \
        /usr/local/openresty/luajit/share/man \
    && rm -f /usr/local/modsecurity/lib/libmodsecurity.a \
        /usr/local/modsecurity/lib/libmodsecurity.la \
        /usr/local/openresty/openssl3/bin/c_rehash \
        /usr/local/openresty/openssl3/lib/*.a \
        /usr/local/lib/libfuzzy.a \
        /usr/local/lib/libfuzzy.la \
        /usr/local/openresty/luajit/lib/*.a \
        /usr/local/openresty/pcre2/lib/*.a \
        /usr/local/openresty/pcre2/lib/*.la \
    && strip --strip-unneeded /usr/sbin/nginx \
    && find /usr/local/modsecurity -type f -perm -u+x -exec strip --strip-unneeded '{}' \; \
    && find /usr/local/openresty/openssl3 -type f -perm -u+x -exec strip --strip-unneeded '{}' \; \
    && find /usr/local/openresty/pcre2 -type f -perm -u+x -exec strip --strip-unneeded '{}' \; \
    && find /usr/local/openresty/luajit -type f -perm -u+x -exec strip --strip-unneeded '{}' \; \
    && find /usr/local/openresty/nginx -type f -perm -u+x -exec strip --strip-unneeded '{}' \; \
    && apk del .build-deps \
    && rm -rf /var/cache/apk/* /var/log/apk.log /etc/nginx/logs \
    && mkdir -p /usr/local/data \
    && curl -fSL --retry 3 --retry-delay 2 $(curl -s https://api.github.com/repos/metowolf/qqwry.dat/releases/latest|jq -r '.assets[0].browser_download_url') -o /usr/local/data/qqwry.dat \
    && mmdb=$(curl -s https://api.github.com/repos/P3TERX/GeoLite.mmdb/releases/latest) \
    && curl -fSL --retry 3 --retry-delay 2 $(echo $mmdb|jq -r '.assets[0].browser_download_url') -o /usr/local/data/$(echo $mmdb|jq -r '.assets[0].name') \
    && curl -fSL --retry 3 --retry-delay 2 $(echo $mmdb|jq -r '.assets[1].browser_download_url') -o /usr/local/data/$(echo $mmdb|jq -r '.assets[1].name') \
    && curl -fSL --retry 3 --retry-delay 2 $(echo $mmdb|jq -r '.assets[2].browser_download_url') -o /usr/local/data/$(echo $mmdb|jq -r '.assets[2].name') \
    && curl -fSL --retry 3 --retry-delay 2 https://github.com/pangongzi/phone/raw/master/src/data/phone.dat -o /usr/local/data/phone.dat

FROM ${RESTY_IMAGE_BASE}:${RESTY_IMAGE_TAG}

ARG TZ=Asia/Shanghai

ENV TZ=${TZ}
# Add additional binaries into PATH for convenience
ENV PATH=$PATH:/usr/local/openresty/luajit/bin:/usr/local/openresty/nginx/sbin:/usr/local/openresty/bin

ENV PKG_CONFIG_PATH=/usr/local/openresty/luajit/lib/pkgconfig:/usr/local/openresty/pcre2/lib/pkgconfig:/usr/local/modsecurity/lib/pkgconfig:/usr/local/lib/pkgconfig:/usr/local/share/pkgconfig:/usr/lib/pkgconfig:/usr/share/pkgconfig

# Add LuaRocks paths
# If OpenResty changes, these may need updating:
#    /usr/local/openresty/bin/resty -e 'print(package.path)'
#    /usr/local/openresty/bin/resty -e 'print(package.cpath)'
ENV LUA_PATH="/etc/nginx/lua/?.ljbc;/usr/local/openresty/site/lualib/?.ljbc;/usr/local/openresty/site/lualib/?/init.ljbc;/usr/local/openresty/lualib/?.ljbc;/usr/local/openresty/lualib/?/init.ljbc;/etc/nginx/lua/?.lua;/usr/local/openresty/site/lualib/?.lua;/usr/local/openresty/site/lualib/?/init.lua;/usr/local/openresty/lualib/?.lua;/usr/local/openresty/lualib/?/init.lua;./?.lua;/usr/local/openresty/luajit/share/luajit-2.1/?.lua;/usr/local/share/lua/5.1/?.lua;/usr/local/share/lua/5.1/?/init.lua;/usr/local/openresty/luajit/share/lua/5.1/?.lua;/usr/local/openresty/luajit/share/lua/5.1/?/init.lua"
ENV LUA_CPATH="/etc/nginx/lua/?.so;/usr/local/openresty/site/lualib/?.so;/usr/local/openresty/lualib/?.so;./?.so;/usr/local/lib/lua/5.1/?.so;/usr/local/openresty/luajit/lib/lua/5.1/?.so;/usr/local/lib/lua/5.1/loadall.so;/usr/local/openresty/luajit/lib/lua/5.1/?.so"

RUN apk add --no-cache \
        bash \
        ca-certificates \
        curl \
        diffutils \
        dumb-init \
        gd \
        geoip \
        jq \
        libcurl \
        libgcc \
        libmaxminddb-libs \
        libstdc++ \
        libxslt \
        perl \
        tzdata \
        unzip \
        util-linux \
        wget \
        yajl \
        zlib \
    && rm -rf /var/cache/apk/* /var/log/apk.log

COPY --from=builder /usr/sbin/nginx /usr/sbin/nginx
COPY --chown=nobody:nobody --from=builder /usr/local/openresty/ /usr/local/openresty/
COPY --from=builder /usr/local/modsecurity/ /usr/local/modsecurity/
COPY --from=builder /usr/local/lib/libfuzzy.so* /usr/local/lib/
COPY --chown=nobody:nobody --from=builder /etc/nginx/ /etc/nginx/
COPY --from=builder /usr/local/data/ /usr/local/data/

RUN apk add --no-cache --virtual .caps libcap \
    && setcap    cap_net_bind_service=+ep /usr/sbin/nginx \
    && setcap -v cap_net_bind_service=+ep /usr/sbin/nginx \
    && setcap    cap_net_bind_service=+ep /usr/bin/dumb-init \
    && setcap -v cap_net_bind_service=+ep /usr/bin/dumb-init \
    && apk del .caps \
    && rm -rf /var/cache/apk/* /var/log/apk.log \
    && mkdir -p /opt/modsecurity/var/log /opt/modsecurity/var/upload /opt/modsecurity/var/audit \
        /var/log/audit /var/log/openresty /var/run/openresty /data/web /usr/local/data \
        /var/cache/openresty/client_body_temp \
        /var/cache/openresty/proxy_temp \
        /var/cache/openresty/fastcgi_temp \
        /var/cache/openresty/uwsgi_temp \
        /var/cache/openresty/scgi_temp \
        /var/cache/openresty/proxy_cache \
        /var/cache/openresty/auth_cache \
        /etc/nginx/sets \
    && ln -sf /usr/share/zoneinfo/${TZ} /etc/localtime \
    && ln -sf /dev/stdout /var/log/openresty/access.log \
    && ln -sf /dev/stderr /var/log/openresty/error.log \
    && ln -sf /var/log/openresty /etc/nginx/logs \
    && chown -R nobody:nobody /opt/modsecurity \
        /data \
        /var/log \
        /var/cache/openresty \
        /var/run/openresty

# Copy nginx configuration files
COPY nginx/ /etc/nginx/
COPY lualib/ /usr/local/openresty/site/lualib/
COPY nginx.conf /etc/nginx/nginx.conf

CMD ["/usr/sbin/nginx", "-g", "daemon off;"]

# Use SIGQUIT instead of default SIGTERM to cleanly drain requests
# See https://github.com/openresty/docker-openresty/blob/master/README.md#tips--pitfalls
STOPSIGNAL SIGQUIT

WORKDIR /etc/nginx

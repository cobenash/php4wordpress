FROM php:8.3-apache-trixie

# TG-4913：官方 base 還沒更新到 2026-11-19 的安全性修正版 8.3.37（時區快取 use-after-free
# CVE-2026-129496、Session、Phar、SOAP 等）時，讓建置直接失敗，不要悄悄推出舊版。
RUN php -r 'exit(version_compare(PHP_VERSION, "8.3.38", "<") ? 1 : 0);'

# TG-4887：官方 php:8.3-apache-bullseye 停在 PHP 8.3.24／Apache 2.4.62，換成官方現在的 base（Debian 13 trixie，PHP 8.3 最新修正版）。
# Apache 升到 trixie 安全來源的最新版（2.4.71-1~deb13u1 起），不鎖版本。
RUN set -eux; \
	apt-get update; \
	apt-get install -y --only-upgrade --no-install-recommends apache2 apache2-bin apache2-data apache2-utils; \
	rm -rf /var/lib/apt/lists/*; \
	dpkg --compare-versions "$(dpkg-query -W -f='${Version}' apache2-bin)" ge '2.4.71'; \
	apache2 -v

# TG-5128（2026-12-09）：官方 base 只會隔幾週重建一次（php:8.3-apache-trixie 最後一次是 11/26），
# 只升 apache 的話重建拿不到 Debian 之後發的修補（glibc 2.41-12+deb13u6 CVE-2026-136270、OpenSSL 等）。
# 所有系統套件升到 trixie 安全來源的最新版，不鎖版本，每次重建都跟著最新的修補。
RUN set -eux; \
	apt-get update; \
	DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends; \
	rm -rf /var/lib/apt/lists/*

# install the PHP extensions we need
RUN set -eux; \
	\
	if command -v a2enmod; then \
		a2enmod rewrite; \
		a2enmod headers; \
		a2enmod expires; \
	fi; \
	\
	savedAptMark="$(apt-mark showmanual)"; \
	\
	apt-get update; \
	apt-get install -y --no-install-recommends \
		libfreetype6-dev \
		libjpeg62-turbo-dev \
		libjpeg-dev \
		libpng-dev \
		libwebp-dev \
		libxpm-dev \
		libpq-dev \
		libzip-dev \
	; \
	\
	docker-php-ext-configure gd \
		--with-freetype \
		--with-jpeg=/usr \
		--with-webp=/usr \
		--with-xpm=/usr \
	; \
	\
	docker-php-ext-install -j "$(nproc)" \
		gd \
		opcache \
		pdo_mysql \
		pdo_pgsql \
		zip \
		bcmath \
		exif \
		mysqli \
	; \
	\
# reset apt-mark's "manual" list so that "purge --auto-remove" will remove all build dependencies
	apt-mark auto '.*' > /dev/null; \
	apt-mark manual $savedAptMark; \
	ldd "$(php -r 'echo ini_get("extension_dir");')"/*.so \
		| awk '/=>/ { print $3 }' \
		| sort -u \
		| xargs -r readlink -f \
		| sort -u \
		| xargs -r dpkg-query -S \
		| cut -d: -f1 \
		| sort -u \
		| xargs -rt apt-mark manual; \
	\
	apt-get purge -y --auto-remove -o APT::AutoRemove::RecommendsImportant=false; \
	rm -rf /var/lib/apt/lists/*

# set recommended PHP.ini settings
# see https://secure.php.net/manual/en/opcache.installation.php
RUN { \
	echo 'opcache.memory_consumption=128'; \
	echo 'opcache.interned_strings_buffer=8'; \
	echo 'opcache.max_accelerated_files=4000'; \
	echo 'opcache.revalidate_freq=2'; \
	echo 'opcache.fast_shutdown=1'; \
	echo 'opcache.enable_cli=1'; \
	} > /usr/local/etc/php/conf.d/opcache-recommended.ini

RUN a2enmod rewrite expires


# Install openssh && nano && supervisor && wp-cli
RUN apt-get update && apt-get install -y openssh-server nano supervisor git && curl -O https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar \
&& php wp-cli.phar --info \
&& chmod +x wp-cli.phar \
&& mv wp-cli.phar /usr/local/bin/wp

# Install Composer In order to use compose
COPY --from=composer:2 /usr/bin/composer /usr/local/bin/

# ADD Configuration to the Container
ADD conf/supervisord.conf /etc/supervisord.conf
ADD conf/apache2.conf /etc/apache2/apache2.conf
ADD conf/php.ini /usr/local/etc/php/

# Add Scripts
ADD scripts/start.sh /start.sh
# 設定檔與啟動腳本一律 root 擁有、群組與其他人不可寫（#5093）：GitLab Runner 以 umask 0000 checkout，
# ADD／COPY 進來的 php.ini、apache2.conf、supervisord.conf 原本是 666，網頁程序（www-data）改得到、容器重啟就生效。
# start.sh 以 root 執行，啟動時用 sed -i 改寫這些檔不受影響（sed -i 保留原權限）。
# 最後檢查 /etc、/usr/local/etc、/start.sh 沒有其他人可寫、或 www-data 擁有的檔，有就建置失敗。
RUN chown root:root /start.sh && chmod 755 /start.sh \
	&& find /etc /usr/local/etc -xdev -type f -perm /022 -exec chmod go-w {} + \
	&& ! find /etc /usr/local/etc /start.sh -xdev ! -type l \( \( -type f -perm /022 \) -o -user www-data -o -group www-data \) | grep .


EXPOSE 443 80

CMD ["/start.sh"]

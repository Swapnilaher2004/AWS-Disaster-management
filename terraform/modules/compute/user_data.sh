
#!/bin/bash
set -euxo pipefail

dnf update -y

dnf install -y \
  nginx \
  curl \
  git

systemctl enable nginx
systemctl start nginx

mkdir -p /opt/shopease

cat > /usr/share/nginx/html/index.html <<'HTML'
<!DOCTYPE html>
<html>
<head>
    <title>ShopEase</title>
</head>
<body>
    <h1>ShopEase - AWS High Availability Platform</h1>
    <p>Golden AMI successfully configured.</p>
    <p>Application deployment will be configured separately.</p>
</body>
</html>
HTML

systemctl restart nginx

"""An FTP server for the provider tests on machines without Docker (python 3 with pyftpdlib and pyopenssl).

    python ftp_test_server.py <folder> <port> <tls port> <user> <password>

Two listeners on 127.0.0.1 over the same folder: a plain one on <port> (with MLSD), and one on <tls port> that offers
explicit TLS with a certificate it signs itself at start and refuses a sign-in or a transfer in the clear.
A test double: passing against it says the provider speaks the protocol, not that every real server agrees.
"""
import datetime
import os
import sys
import tempfile

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID
from pyftpdlib.authorizers import DummyAuthorizer
from pyftpdlib.handlers import FTPHandler, TLS_FTPHandler
from pyftpdlib.servers import FTPServer

ROOT, PORT, TLS_PORT, USER, PASSWORD = os.path.abspath(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3]), sys.argv[4], sys.argv[5]


def certificate():
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "dualis-test")])
    now = datetime.datetime.now(datetime.timezone.utc)
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
            .serial_number(x509.random_serial_number()).not_valid_before(now - datetime.timedelta(days=1))
            .not_valid_after(now + datetime.timedelta(days=2)).sign(key, hashes.SHA256()))
    handle, path = tempfile.mkstemp(suffix=".pem")
    with os.fdopen(handle, "wb") as f:
        f.write(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.TraditionalOpenSSL, serialization.NoEncryption()))
        f.write(cert.public_bytes(serialization.Encoding.PEM))
    return path


def listen(handler, port):
    authorizer = DummyAuthorizer()
    authorizer.add_user(USER, PASSWORD, ROOT, perm="elradfmwMT")
    handler.authorizer = authorizer
    handler.passive_ports = range(port + 100, port + 140)
    return FTPServer(("127.0.0.1", port), handler)


class Plain(FTPHandler):
    pass


class Secure(TLS_FTPHandler):
    certfile = certificate()
    tls_control_required = True
    tls_data_required = True


# Both listeners share pyftpdlib's one event loop; serving either serves both.
listen(Plain, PORT)
listen(Secure, TLS_PORT).serve_forever()

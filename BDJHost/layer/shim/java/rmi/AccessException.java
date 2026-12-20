package java.rmi; public class AccessException extends RemoteException { public AccessException(String s) { super(s); } public AccessException(String s, Exception ex) { super(s, ex); } }

// AWS clients. Credentials come from AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY,
// which the Function App resolves from Azure Key Vault references at runtime.
import { S3Client, PutObjectCommand, GetObjectCommand, DeleteObjectCommand } from "@aws-sdk/client-s3";
import { getSignedUrl } from "@aws-sdk/s3-request-presigner";
import { DynamoDBClient } from "@aws-sdk/client-dynamodb";
import {
  DynamoDBDocumentClient, PutCommand, GetCommand, QueryCommand, DeleteCommand,
} from "@aws-sdk/lib-dynamodb";

const region = process.env.AWS_REGION;
export const bucket = process.env.NOTES_BUCKET;
export const table = process.env.NOTES_TABLE;

const s3 = new S3Client({ region });
const ddb = DynamoDBDocumentClient.from(new DynamoDBClient({ region }));

export const presignUpload = (key, contentType) =>
  getSignedUrl(s3, new PutObjectCommand({ Bucket: bucket, Key: key, ContentType: contentType }), { expiresIn: 300 });

export const presignDownload = (key, fileName) =>
  getSignedUrl(
    s3,
    new GetObjectCommand({
      Bucket: bucket,
      Key: key,
      ResponseContentDisposition: `attachment; filename="${fileName.replace(/"/g, "")}"`,
    }),
    { expiresIn: 300 }
  );

export const deleteObject = (key) => s3.send(new DeleteObjectCommand({ Bucket: bucket, Key: key }));

export const putNote = (item) => ddb.send(new PutCommand({ TableName: table, Item: item }));

export const getNote = async (userId, noteId) =>
  (await ddb.send(new GetCommand({ TableName: table, Key: { userId, noteId } }))).Item;

export const listNotes = async (userId) =>
  (await ddb.send(new QueryCommand({
    TableName: table,
    KeyConditionExpression: "userId = :u",
    ExpressionAttributeValues: { ":u": userId },
  }))).Items || [];

export const deleteNote = (userId, noteId) =>
  ddb.send(new DeleteCommand({ TableName: table, Key: { userId, noteId } }));
